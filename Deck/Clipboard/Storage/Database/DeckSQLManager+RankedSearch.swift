// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
import SQLite3
import CryptoKit
import os.lock

extension DeckSQLManager {
    /// Only eligible rows consume the ranking window. SQL cannot check encrypted
    /// application names or file extensions, so resume from the last unfiltered row.
    nonisolated func semanticWindow(
        filter: SQLite.Expression<Bool>?, limit: Int, securityMode: Bool,
        appFilter: SearchRuleFilters.AppFilter?, inferredFacets: [SearchQueryTerm] = [],
        isCurrent: @Sendable () -> Bool
    ) async -> ([Int64: Row], [SemanticSearchService.RankCandidate]) {
        let needsPaging = appFilter != nil || inferredFacets.contains {
            !$0.facetHints.pasteboardTypes.isEmpty || !$0.facetHints.fileExtensions.isEmpty
        }
        let pageSize = needsPaging ? min(500, max(64, limit)) : limit
        var rowsByID: [Int64: Row] = [:]
        var candidates: [SemanticSearchService.RankCandidate] = []
        var cursor: RowCursor?
        repeat {
            guard !Task.isCancelled, isCurrent() else { return ([:], []) }
            let page = await fetchListPage(filter: filter, limit: pageSize, cursor: cursor)
            guard !page.isEmpty else { break }
            let rows = if let appFilter { await EncryptedSearchCache.filterByApp(page, matching: appFilter) } else { page }
            let eligible = await prepareSemanticCandidates(
                in: rows, securityMode: securityMode, inferredFacets: inferredFacets, isCurrent: isCurrent
            )
            guard !Task.isCancelled, isCurrent() else { return ([:], []) }
            let batch = Dictionary(uniqueKeysWithValues: rows.compactMap { row -> (Int64, Row)? in
                (try? row.get(Col.id)).map { ($0, row) }
            })
            for candidate in eligible where rowsByID[candidate.id] == nil {
                rowsByID[candidate.id] = batch[candidate.id]
                candidates.append(candidate)
                if candidates.count == limit { break }
            }
            guard needsPaging, page.count == pageSize else { break }
            cursor = self.cursor(from: page.last)
        } while candidates.count < limit && cursor != nil
        return (rowsByID, candidates)
    }

    @concurrent
    nonisolated func prepareSemanticCandidates(
        in rows: [Row], securityMode: Bool,
        inferredFacets: [SearchQueryTerm] = [],
        isCurrent: @Sendable () -> Bool,
        loadKey: @Sendable () async -> SymmetricKey? = SecurityService.loadSearchKey
    ) async -> [SemanticSearchService.RankCandidate] {
        let formats = inferredFacets.filter {
            !$0.facetHints.pasteboardTypes.isEmpty || !$0.facetHints.fileExtensions.isEmpty
        }.map(SearchQueryMatcher.PreparedTerm.init)
        var candidates: [SemanticSearchService.RankCandidate] = []
        candidates.reserveCapacity(rows.count)
        var key: SymmetricKey?
        var requestedKey = false
        for row in rows {
            guard !Task.isCancelled, isCurrent() else { return [] }
            guard let fields = try? ClipboardRowFields(row) else { continue }
            let raw = fields.searchText
            var text = raw
            if securityMode || (try? row.get(Col.isEncrypted)) == true,
               let data = Data(base64Encoded: raw), data.count >= 28 {
                if !requestedKey {
                    requestedKey = true
                    key = await loadKey()
                    guard !Task.isCancelled, isCurrent() else { return [] }
                }
                if let key, let decrypted = SecurityService.decryptWithKeySilently(data, using: key),
                   let plaintext = String(data: decrypted, encoding: .utf8) {
                    text = plaintext
                }
            }
            // The encrypted SQL prefilter cannot inspect file extensions. Verify them
            // after decryption, before normalization can truncate or alter the path.
            if fields.type == SearchQuery.fileURLPasteboardType, !formats.isEmpty {
                let candidate = SearchCandidate(
                    title: "", text: text, appName: "", appPath: fields.appPath,
                    itemType: fields.itemType, pasteboardType: fields.type, tagId: fields.tagId,
                    timestamp: fields.timestamp
                )
                guard SearchQueryMatcher.satisfiesAllInferredFacets(formats, against: candidate) else { continue }
            }
            let normalized = SemanticSearchService.normalizedSemanticText(text)
            if !normalized.isEmpty {
                candidates.append(.init(id: fields.id, timestamp: fields.timestamp, normalizedText: normalized))
            }
        }
        return candidates
    }

    private nonisolated struct SearchProjection: Sendable {
        let snapshots: [SearchSnapshot]
        let idsByUnique: [String: Int64]
        let dataVersion: Int64
    }

    nonisolated struct HybridSearchEntry: Sendable {
        let id: Int64
        let timestamp: Int64
        let text: String
        let appName: String
        let appPath: String
        let title: String?
        let itemType: String
        let pasteboardType: String
        let tagId: Int
        let receivedFromLAN: Bool
    }

    nonisolated struct HybridSearchProjection: Sendable {
        let entries: [HybridSearchEntry]
        fileprivate let generation: UUID
        fileprivate let dataVersion: Int64
    }

    @concurrent
    nonisolated func projectHybridSearch(
        ids: [Int64], filter: SQLite.Expression<Bool>?
    ) async -> HybridSearchProjection? {
        guard !ids.isEmpty, let generation = dbPathLock.withLock({ snapshotSearchGeneration }) else { return nil }
        let query = Table("ClipboardHistory").select(
            Col.id, Col.ts, Col.searchText, Col.appName, Col.appPath, Col.customTitle,
            Col.itemType, Col.type, Col.tagId, Col.receivedFromLan, Col.isEncrypted
        )
        let result = await readHybridSearchSnapshot(query, ids: ids, filter: filter, generation: generation) { row -> HybridSearchEntry? in
            guard try !row.get(Col.isEncrypted) else { return nil }
            return try HybridSearchEntry(
                id: row.get(Col.id),
                timestamp: row.get(Col.ts),
                text: row.get(Col.searchText),
                appName: row.get(Col.appName),
                appPath: row.get(Col.appPath),
                title: ClipboardItem.normalizedCustomTitle(row.get(Col.customTitle)),
                itemType: row.get(Col.itemType),
                pasteboardType: row.get(Col.type),
                tagId: row.get(Col.tagId),
                receivedFromLAN: (try? row.get(Col.receivedFromLan)) ?? false
            )
        }
        guard let (entries, dataVersion) = result else { return nil }
        return HybridSearchProjection(entries: entries, generation: generation, dataVersion: dataVersion)
    }

    @concurrent
    nonisolated func hydrateHybridSearch(
        ids: [Int64], filter: SQLite.Expression<Bool>?, projection: HybridSearchProjection
    ) async -> [Row]? {
        let query = listModeBaseQuery(table: Table("ClipboardHistory"))
        let result = await readHybridSearchSnapshot(
            query, ids: ids, filter: filter,
            generation: projection.generation, expectedVersion: projection.dataVersion
        ) { $0 }
        return result?.0
    }

    private nonisolated func readHybridSearchSnapshot<Result: Sendable>(
        _ base: Table, ids: [Int64], filter: SQLite.Expression<Bool>?, generation: UUID,
        expectedVersion: Int64? = nil, _ project: @escaping (Row) throws -> Result?
    ) async -> ([Result], Int64)? {
        guard !Task.isCancelled, vecSearchAllowed else { return nil }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let result = await withTaskCancellationHandler {
            try? await asyncOnDBReadQueue { () throws -> ([Result], Int64)? in
                guard !cancelled.withLock({ $0 }),
                      self.dbPathLock.withLock({ self.snapshotSearchGeneration }) == generation,
                      let db = self.readerDb,
                      let dataVersion = try db.scalar("PRAGMA data_version") as? Int64,
                      expectedVersion == nil || expectedVersion == dataVersion else { return nil }
                let query = filter.map { base.filter($0) } ?? base
                var results: [Result] = []
                results.reserveCapacity(ids.count)
                for chunk in ids.chunked(into: 900) {
                    guard !cancelled.withLock({ $0 }) else { return nil }
                    let rows = try db.prepareRowIterator(query.filter(chunk.contains(Col.id)))
                    while let row = try rows.failableNext() {
                        guard !cancelled.withLock({ $0 }), let value = try project(row) else { return nil }
                        results.append(value)
                    }
                }
                // Every read uses this connection; a commit by the writer can invalidate a chunk or the ranking.
                guard results.count == ids.count,
                      try db.scalar("PRAGMA data_version") as? Int64 == dataVersion else { return nil }
                return (results, dataVersion)
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        guard !Task.isCancelled, vecSearchAllowed,
              dbPathLock.withLock({ snapshotSearchGeneration }) == generation else { return nil }
        return result
    }

    nonisolated struct RankedSearchFallbackResult: Sendable {
        let rows: [Row]
        let orderedIDs: [Int64]
    }

    /// Rank previews' metadata off queue, then hydrate only the matching rows (or first page
    /// when `hydrateLimit` is set) if the reader is unchanged.
    nonisolated func fetchRankedSearchFallback(
        query: SearchQuery,
        mode: SearchMode,
        filter: SQLite.Expression<Bool>?,
        scanLimit: Int,
        hydrateLimit: Int? = nil,
        prioritizeTitleMatches: Bool = false
    ) async -> RankedSearchFallbackResult? {
        guard !Task.isCancelled, !DeckUserDefaults.securityModeEnabled,
              let generation = dbPathLock.withLock({ snapshotSearchGeneration }) else { return nil }

        #if DECK_NEON_KERNELS
        if filter == nil, (mode == .mixed || mode == .fuzzy || mode == .semantic),
           query.isSinglePlainTerm, !query.usesFacetedSearch,
           !SearchService.looksLikeRegexQuery(query.raw),
           let asciiNeedle = Self.prepareStreamingASCIINeedle(query.raw) {
            switch await streamRankedSearchFallback(
                query: query.raw, asciiNeedle: asciiNeedle, isMixed: mode != .fuzzy,
                scanLimit: scanLimit, hydrateLimit: hydrateLimit,
                prioritizeTitleMatches: prioritizeTitleMatches, generation: generation
            ) {
            case .result(let result):
                return result
            case .abort:
                return nil
            case .useLegacy:
                break
            }
            guard !Task.isCancelled, !DeckUserDefaults.securityModeEnabled,
                  dbPathLock.withLock({ snapshotSearchGeneration }) == generation else { return nil }
        }
        #endif

        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let task = Task.detached(priority: .userInitiated) { () -> RankedSearchFallbackResult? in
            guard let projection = try? await self.asyncOnDBReadQueue({
                try self.projectSearchFallback(filter: filter, scanLimit: scanLimit, generation: generation, cancelled: cancelled)
            }), !Task.isCancelled else { return nil }

            let rankedIDs = SearchService.shared.searchUniqueIds(
                query: query, within: projection.snapshots, mode: mode, cachePreparedText: false
            )
            guard !Task.isCancelled else { return nil }
            var orderedIDs = rankedIDs.compactMap { projection.idsByUnique[$0] }
            if prioritizeTitleMatches {
                orderedIDs = Self.prioritizeProjectedTitleMatches(
                    orderedIDs, snapshots: projection.snapshots, query: query.raw
                )
            }
            let idsToHydrate = hydrateLimit.map { Array(orderedIDs.prefix($0)) } ?? orderedIDs
            let dataVersion = projection.dataVersion
            let projectedCount = projection.snapshots.count
            guard let hydrated = try? await self.asyncOnDBReadQueue({
                try self.hydrateRankedSearchFallback(
                    idsToHydrate, filter: filter, scanLimit: scanLimit, projectedCount: projectedCount,
                    generation: generation, dataVersion: dataVersion, cancelled: cancelled
                )
            }) else { return nil }
            return RankedSearchFallbackResult(rows: hydrated, orderedIDs: orderedIDs)
        }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            cancelled.withLock { $0 = true }
            task.cancel()
        }

        guard !Task.isCancelled, !DeckUserDefaults.securityModeEnabled,
              dbPathLock.withLock({ snapshotSearchGeneration }) == generation else { return nil }
        return result
    }

    private nonisolated static func prioritizeProjectedTitleMatches(
        _ orderedIDs: [Int64],
        snapshots: [SearchSnapshot],
        query: String
    ) -> [Int64] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !orderedIDs.isEmpty else { return orderedIDs }
        var titleByRow: [Int64: String] = [:]
        titleByRow.reserveCapacity(snapshots.count)
        for snap in snapshots where !snap.title.isEmpty {
            titleByRow[snap.rowId] = snap.title
        }
        guard !titleByRow.isEmpty else { return orderedIDs }
        var titleMatches: [Int64] = []
        var rest: [Int64] = []
        rest.reserveCapacity(orderedIDs.count)
        for id in orderedIDs {
            if let title = titleByRow[id],
               (SearchService.asciiCaseInsensitiveContains(trimmed, in: title)
                ?? SearchService.containsExactQueryFallback(trimmed, in: title)) {
                titleMatches.append(id)
            } else {
                rest.append(id)
            }
        }
        return titleMatches.isEmpty ? orderedIDs : (titleMatches + rest)
    }

    #if DECK_NEON_KERNELS
    private nonisolated enum StreamFallbackOutcome: Sendable {
        case result(RankedSearchFallbackResult)
        case abort
        case useLegacy
    }

    private nonisolated enum StreamScanResult {
        case matched(orderedIDs: [Int64], projectedCount: Int, dataVersion: Int64)
        case abort
        case useLegacy
    }

    private nonisolated static let rankedFallbackScanSQL = """
        SELECT id, unique_id, timestamp, search_text, app_name, custom_title, is_encrypted, app_path
        FROM ClipboardHistory
        ORDER BY timestamp DESC, id DESC
        LIMIT ?
        """

    private nonisolated static func prepareStreamingASCIINeedle(_ query: String) -> [UInt8]? {
        let build: (UnsafeBufferPointer<UInt8>) -> [UInt8]? = { qBuf in
            guard qBuf.count > 0, let qBase = qBuf.baseAddress else { return nil }
            var lower = [UInt8](repeating: 0, count: qBuf.count)
            let written = lower.withUnsafeMutableBufferPointer { dst -> Int64 in
                guard let dBase = dst.baseAddress else { return -1 }
                return deck_exact_ascii_prepare_needle_neon(qBase, qBuf.count, dBase, dst.count)
            }
            return written == Int64(qBuf.count) ? lower : nil
        }
        if let fast = query.utf8.withContiguousStorageIfAvailable(build) { return fast }
        var copy = query
        return copy.withUTF8(build)
    }

    @inline(__always)
    private nonisolated static func isASCIIWhitespaceOrNewline(_ b: UInt8) -> Bool {
        b == 0x20 || (b &- 0x09) <= 0x04
    }

    @inline(__always)
    private nonisolated static func utf8String(from ptr: UnsafePointer<UInt8>, count: Int) -> String {
        String(decoding: UnsafeBufferPointer(start: ptr, count: count), as: UTF8.self)
    }

    private nonisolated func streamRankedSearchFallback(
        query: String,
        asciiNeedle: [UInt8],
        isMixed: Bool,
        scanLimit: Int,
        hydrateLimit: Int?,
        prioritizeTitleMatches: Bool,
        generation: UUID
    ) async -> StreamFallbackOutcome {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let outcome: StreamFallbackOutcome = await withTaskCancellationHandler {
            (try? await asyncOnDBReadQueue { () throws -> StreamFallbackOutcome in
                let scanned = try self.scanRankedFallbackOnReader(
                    query: query, asciiNeedle: asciiNeedle, isMixed: isMixed,
                    scanLimit: scanLimit, prioritizeTitleMatches: prioritizeTitleMatches,
                    generation: generation, cancelled: cancelled
                )
                switch scanned {
                case .abort:
                    return .abort
                case .useLegacy:
                    return .useLegacy
                case .matched(let orderedIDs, let projectedCount, let dataVersion):
                    let idsToHydrate = hydrateLimit.map { Array(orderedIDs.prefix($0)) } ?? orderedIDs
                    if idsToHydrate.isEmpty {
                        return .result(RankedSearchFallbackResult(rows: [], orderedIDs: orderedIDs))
                    }
                    guard let hydrated = try self.hydrateRankedSearchFallback(
                        idsToHydrate, filter: nil, scanLimit: scanLimit, projectedCount: projectedCount,
                        generation: generation, dataVersion: dataVersion, cancelled: cancelled
                    ) else { return .abort }
                    return .result(RankedSearchFallbackResult(rows: hydrated, orderedIDs: orderedIDs))
                }
            }) ?? .abort
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        guard !Task.isCancelled, !DeckUserDefaults.securityModeEnabled,
              dbPathLock.withLock({ snapshotSearchGeneration }) == generation else { return .abort }
        return outcome
    }

    private nonisolated func scanRankedFallbackOnReader(
        query: String,
        asciiNeedle: [UInt8],
        isMixed: Bool,
        scanLimit: Int,
        prioritizeTitleMatches: Bool,
        generation: UUID,
        cancelled: OSAllocatedUnfairLock<Bool>
    ) throws -> StreamScanResult {
        guard !cancelled.withLock({ $0 }),
              dbPathLock.withLock({ snapshotSearchGeneration }) == generation,
              let db = readerDb,
              let dataVersion = try db.scalar("PRAGMA data_version") as? Int64 else { return .abort }

        let stmt: OpaquePointer
        if let existing = readerRankedFallbackStatement {
            stmt = existing
        } else {
            // Confirm partial unique index enforces distinct non-empty unique_id values before skipping the dedup dictionary.
            let hasUniqueIdx = (try? db.scalar(
                "SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = 'idx_clipboardhistory_unique_id' AND sql LIKE '%UNIQUE%' LIMIT 1"
            )) != nil
            guard hasUniqueIdx else { return .useLegacy }
            var prepared: OpaquePointer?
            guard sqlite3_prepare_v3(
                db.handle, Self.rankedFallbackScanSQL, -1,
                UInt32(SQLITE_PREPARE_PERSISTENT), &prepared, nil
            ) == SQLITE_OK, let prepared else { return .useLegacy }
            readerRankedFallbackStatement = prepared
            stmt = prepared
        }
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        guard sqlite3_bind_int64(stmt, 1, Int64(scanLimit)) == SQLITE_OK else { return .useLegacy }

        let baseThreshold = SearchService.shared.fuzzyThreshold
        let trimmedQuery = prioritizeTitleMatches ? query.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let checkTitlePriority = prioritizeTitleMatches && !trimmedQuery.isEmpty
        let trimmedMatchesQuery = checkTitlePriority && trimmedQuery.utf8.count == query.utf8.count
        let trimmedNeedle: [UInt8]? = checkTitlePriority
            ? (trimmedMatchesQuery ? asciiNeedle : Self.prepareStreamingASCIINeedle(trimmedQuery))
            : nil
        var lazyPattern: FuseSearch.Pattern?
        var exactTitleMatches: [Int64] = []
        var exactOtherMatches: [Int64] = []
        var fuzzyMatches: [(rowId: Int64, timestamp: Int64, score: Double, titleMatch: Bool)] = []
        var projectedCount = 0

        @inline(__always)
        func resolvePattern() -> FuseSearch.Pattern {
            if let existing = lazyPattern { return existing }
            let built = SearchService.shared.prepareFuzzyPattern(query)
            lazyPattern = built
            return built
        }

        @inline(__always)
        func titleContainsTrimmed(ptr: UnsafePointer<UInt8>, len: Int, unicodeBoundary: Bool) -> Bool {
            if !unicodeBoundary, let tn = trimmedNeedle {
                let rc = tn.withUnsafeBufferPointer { tBuf -> Int32 in
                    guard let tBase = tBuf.baseAddress else { return -1 }
                    return deck_exact_ascii_contains_prepared_neon(ptr, len, tBase, tBuf.count)
                }
                if rc == 1 { return true }
                if rc == 0 { return false }
            }
            let trimmedTitle = Self.utf8String(from: ptr, count: len).trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmedTitle.isEmpty && SearchService.containsExactQueryFallback(trimmedQuery, in: trimmedTitle)
        }

        let scanError: StreamScanResult? = asciiNeedle.withUnsafeBufferPointer { needleBuf in
            guard let needleBase = needleBuf.baseAddress else { return .useLegacy }
            let needleLen = needleBuf.count

            while true {
                if (projectedCount & 63) == 0 && cancelled.withLock({ $0 }) { return .abort }
                let stepRC = sqlite3_step(stmt)
                if stepRC == SQLITE_DONE { break }
                guard stepRC == SQLITE_ROW else { return .useLegacy }
                projectedCount &+= 1

                guard sqlite3_column_int(stmt, 6) == 0 else { return .abort }
                guard sqlite3_column_type(stmt, 1) != SQLITE_NULL,
                      sqlite3_column_bytes(stmt, 1) > 0 else { return .abort }

                let rowId = sqlite3_column_int64(stmt, 0)
                let timestamp = sqlite3_column_int64(stmt, 2)
                // The scalar matcher also searches the source bundle's display name.
                // Keep it out of the text kernel's column loop, which treats paths as body text.
                func field(_ index: Int32) -> String {
                    guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
                    return Self.utf8String(from: ptr, count: Int(sqlite3_column_bytes(stmt, index)))
                }
                let bundle = SearchQuery.appBundleName(from: field(7))
                func matchesApp() -> Bool {
                    if !bundle.isEmpty, SearchService.containsExactQueryFallback(query, in: bundle) { return true }
                    guard query.count >= 3, !query.contains(where: \.isWhitespace) else { return false }
                    for name in [field(4), bundle] where name.contains(where: \.isWhitespace) {
                        if SearchService.containsExactQueryFallback(query, in: SearchQuery.removingSpaces(name)) { return true }
                    }
                    return false
                }
                let hasExactAlready = !exactTitleMatches.isEmpty || !exactOtherMatches.isEmpty

                if isMixed && hasExactAlready {
                    var matched = false
                    var titleExact = false
                    var col: Int32 = 5
                    while col >= 3 {
                        defer { col &-= 1 }
                        guard sqlite3_column_type(stmt, col) != SQLITE_NULL,
                              let rawPtr = sqlite3_column_text(stmt, col) else { continue }
                        let rawLen = Int(sqlite3_column_bytes(stmt, col))
                        guard rawLen > 0 else { continue }

                        var ptr = rawPtr
                        var len = rawLen
                        if col == 5 {
                            while len > 0 && Self.isASCIIWhitespaceOrNewline(ptr[0]) { ptr += 1; len -= 1 }
                            while len > 0 && Self.isASCIIWhitespaceOrNewline(ptr[len - 1]) { len -= 1 }
                            if len == 0 { continue }
                            let unicodeBoundary = ptr[0] >= 0x80 || ptr[len - 1] >= 0x80
                            if checkTitlePriority && !trimmedMatchesQuery {
                                titleExact = titleContainsTrimmed(ptr: ptr, len: len, unicodeBoundary: unicodeBoundary)
                            }
                            if unicodeBoundary {
                                let trimmed = Self.utf8String(from: ptr, count: len).trimmingCharacters(in: .whitespacesAndNewlines)
                                if !trimmed.isEmpty && SearchService.containsExactQueryFallback(query, in: trimmed) {
                                    matched = true
                                    if trimmedMatchesQuery { titleExact = true }
                                    break
                                }
                                continue
                            }
                        }

                        let rc = deck_exact_ascii_contains_prepared_neon(ptr, len, needleBase, needleLen)
                        if rc == 1 {
                            matched = true
                            if col == 5 && trimmedMatchesQuery { titleExact = true }
                            break
                        } else if rc < 0 {
                            let raw = Self.utf8String(from: ptr, count: len)
                            let text = col == 5 ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : raw
                            if !text.isEmpty && SearchService.containsExactQueryFallback(query, in: text) {
                                matched = true
                                if col == 5 && trimmedMatchesQuery { titleExact = true }
                                break
                            }
                        }
                    }
                    if matched || matchesApp() {
                        if titleExact { exactTitleMatches.append(rowId) } else { exactOtherMatches.append(rowId) }
                    }
                } else {
                    var bestScore: Double?
                    var rowIsExact = false
                    var titleExact = false
                    var col: Int32 = 5
                    while col >= 3 {
                        defer { col &-= 1 }
                        if rowIsExact || (!isMixed && bestScore == 0.0) { break }
                        guard sqlite3_column_type(stmt, col) != SQLITE_NULL,
                              let rawPtr = sqlite3_column_text(stmt, col) else { continue }
                        let rawLen = Int(sqlite3_column_bytes(stmt, col))
                        guard rawLen > 0 else { continue }

                        var ptr = rawPtr
                        var len = rawLen
                        var unicodeFallback = false
                        if col == 5 {
                            while len > 0 && Self.isASCIIWhitespaceOrNewline(ptr[0]) { ptr += 1; len -= 1 }
                            while len > 0 && Self.isASCIIWhitespaceOrNewline(ptr[len - 1]) { len -= 1 }
                            if len == 0 { continue }
                            if ptr[0] >= 0x80 || ptr[len - 1] >= 0x80 { unicodeFallback = true }
                            if checkTitlePriority && !trimmedMatchesQuery {
                                titleExact = titleContainsTrimmed(ptr: ptr, len: len, unicodeBoundary: unicodeFallback)
                            }
                        }

                        if !unicodeFallback {
                            let effThreshold = bestScore.map { min(baseThreshold, $0) } ?? baseThreshold
                            let score = deck_fuse_score_ci_ascii_neon(ptr, len, needleBase, needleLen, effThreshold)
                            if score == 0.0 {
                                if col == 5 && trimmedMatchesQuery { titleExact = true }
                                if isMixed { rowIsExact = true; break }
                                bestScore = 0.0; break
                            } else if score > 0.0 {
                                bestScore = bestScore.map { min($0, score) } ?? score
                                continue
                            } else if score == -1.0 {
                                continue
                            }
                        }

                        let raw = Self.utf8String(from: ptr, count: len)
                        let text = col == 5 ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : raw
                        guard !text.isEmpty else { continue }
                        let exactHit = SearchService.containsExactQueryFallback(query, in: text)
                        if col == 5 && trimmedMatchesQuery && exactHit {
                            titleExact = true
                        }
                        if isMixed && exactHit {
                            rowIsExact = true; break
                        }
                        if let score = SearchService.shared.scoreFuzzyLowercased(resolvePattern(), in: text) {
                            bestScore = bestScore.map { min($0, score) } ?? score
                        }
                    }

                    if isMixed, !rowIsExact { rowIsExact = matchesApp() }
                    if !rowIsExact, bestScore != 0, !bundle.isEmpty,
                       let score = SearchService.shared.scoreFuzzyLowercased(resolvePattern(), in: bundle) {
                        bestScore = min(bestScore ?? score, score)
                    }
                    if rowIsExact {
                        if titleExact { exactTitleMatches.append(rowId) } else { exactOtherMatches.append(rowId) }
                        fuzzyMatches.removeAll(keepingCapacity: false)
                    } else if !hasExactAlready, let score = bestScore {
                        fuzzyMatches.append((rowId: rowId, timestamp: timestamp, score: score, titleMatch: titleExact))
                    }
                }
            }
            return nil
        }
        if let scanError { return scanError }

        guard !cancelled.withLock({ $0 }),
              dbPathLock.withLock({ snapshotSearchGeneration }) == generation,
              try db.scalar("PRAGMA data_version") as? Int64 == dataVersion else { return .abort }

        let orderedIDs: [Int64]
        if !exactTitleMatches.isEmpty || !exactOtherMatches.isEmpty {
            // SQL already scanned in (timestamp DESC, id DESC) order; partition preserves order.
            orderedIDs = exactTitleMatches.isEmpty ? exactOtherMatches : (exactTitleMatches + exactOtherMatches)
        } else if !fuzzyMatches.isEmpty {
            fuzzyMatches.sort { lhs, rhs in
                if lhs.titleMatch != rhs.titleMatch { return lhs.titleMatch }
                let l = lhs.score.isNaN ? 1.0 : lhs.score
                let r = rhs.score.isNaN ? 1.0 : rhs.score
                if l != r { return l < r }
                if lhs.timestamp != rhs.timestamp { return lhs.timestamp > rhs.timestamp }
                return lhs.rowId > rhs.rowId
            }
            orderedIDs = fuzzyMatches.map(\.rowId)
        } else {
            orderedIDs = []
        }
        return .matched(orderedIDs: orderedIDs, projectedCount: projectedCount, dataVersion: dataVersion)
    }
    #endif

    private nonisolated func projectSearchFallback(
        filter: SQLite.Expression<Bool>?,
        scanLimit: Int,
        generation: UUID,
        cancelled: OSAllocatedUnfairLock<Bool>
    ) throws -> SearchProjection? {
        guard !cancelled.withLock({ $0 }),
              dbPathLock.withLock({ snapshotSearchGeneration }) == generation,
              let db = readerDb,
              let dataVersion = try db.scalar("PRAGMA data_version") as? Int64 else { return nil }

        let table = Table("ClipboardHistory")
        var rankedQuery = table.select(
            Col.id, Col.uniqueId, Col.ts, Col.searchText, Col.appName, Col.appPath,
            Col.customTitle, Col.itemType, Col.type, Col.tagId, Col.receivedFromLan, Col.isEncrypted
        )
        if let filter { rankedQuery = rankedQuery.filter(filter) }
        let candidates = try db.prepareRowIterator(rankedQuery.order(Col.ts.desc, Col.id.desc).limit(scanLimit))
        var snapshots: [SearchSnapshot] = []
        var idsByUnique: [String: Int64] = [:]
        while let row = try candidates.failableNext() {
            guard !cancelled.withLock({ $0 }), try row.get(Col.isEncrypted) == false else { return nil }
            let id = try row.get(Col.id)
            let uniqueID = try row.get(Col.uniqueId)
            // Empty and duplicate keys depend on the legacy path's shared ranking cache.
            guard !uniqueID.isEmpty, idsByUnique.updateValue(id, forKey: uniqueID) == nil else { return nil }
            snapshots.append(try SearchSnapshot(
                uniqueId: uniqueID,
                rowId: id,
                timestamp: row.get(Col.ts),
                title: row.get(Col.customTitle)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                text: row.get(Col.searchText),
                appName: row.get(Col.appName),
                appPath: row.get(Col.appPath),
                itemType: row.get(Col.itemType),
                pasteboardType: row.get(Col.type),
                tagId: row.get(Col.tagId),
                receivedFromLAN: (try? row.get(Col.receivedFromLan)) ?? false
            ))
        }

        guard dbPathLock.withLock({ snapshotSearchGeneration }) == generation,
              try db.scalar("PRAGMA data_version") as? Int64 == dataVersion else { return nil }
        return SearchProjection(snapshots: snapshots, idsByUnique: idsByUnique, dataVersion: dataVersion)
    }

    private nonisolated func hydrateRankedSearchFallback(
        _ orderedIDs: [Int64],
        filter: SQLite.Expression<Bool>?,
        scanLimit: Int,
        projectedCount: Int,
        generation: UUID,
        dataVersion: Int64,
        cancelled: OSAllocatedUnfairLock<Bool>
    ) throws -> [Row]? {
        guard !cancelled.withLock({ $0 }),
              dbPathLock.withLock({ snapshotSearchGeneration }) == generation,
              let db = readerDb,
              try db.scalar("PRAGMA data_version") as? Int64 == dataVersion else { return nil }
        if orderedIDs.isEmpty { return [] }

        try db.execute("BEGIN DEFERRED")
        var committed = false
        defer { if !committed { try? db.execute("ROLLBACK") } }
        guard try db.scalar("PRAGMA data_version") as? Int64 == dataVersion else { return nil }

        let base = listModeBaseQuery(table: Table("ClipboardHistory"))
        let queries: [Table]
        let wantedIDs: Set<Int64>?
        if !orderedIDs.isEmpty, orderedIDs.count * 2 >= projectedCount {
            var dense = base
            if let filter { dense = dense.filter(filter) }
            queries = [dense.order(Col.ts.desc, Col.id.desc).limit(scanLimit)]
            wantedIDs = orderedIDs.count == projectedCount ? nil : Set(orderedIDs)
        } else {
            let sortedIDs = orderedIDs.sorted()
            queries = stride(from: 0, to: sortedIDs.count, by: 500).map { offset in
                let ids = Array(sortedIDs[offset..<min(offset + 500, sortedIDs.count)])
                return base.filter(ids.contains(Col.id))
            }
            wantedIDs = nil
        }

        var rowsByID: [Int64: Row] = [:]
        rowsByID.reserveCapacity(orderedIDs.count)
        for query in queries {
            guard !cancelled.withLock({ $0 }) else { return nil }
            let matches = try db.prepareRowIterator(query)
            while let row = try matches.failableNext() {
                guard !cancelled.withLock({ $0 }) else { return nil }
                let id = try row.get(Col.id)
                if wantedIDs?.contains(id) != false { rowsByID[id] = row }
            }
        }

        try db.execute("COMMIT")
        committed = true
        // Under overlapping writes, let the original paginated fallback resolve the search.
        guard rowsByID.count == orderedIDs.count,
              dbPathLock.withLock({ snapshotSearchGeneration }) == generation,
              try db.scalar("PRAGMA data_version") as? Int64 == dataVersion else { return nil }
        return orderedIDs.compactMap { rowsByID[$0] }
    }
}
