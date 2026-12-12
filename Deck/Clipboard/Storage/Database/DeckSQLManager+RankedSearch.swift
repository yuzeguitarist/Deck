// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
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

    /// Rank previews' metadata off queue, then hydrate only the matching rows if the reader is unchanged.
    nonisolated func fetchRankedSearchFallback(
        query: SearchQuery,
        mode: SearchMode,
        filter: SQLite.Expression<Bool>?,
        scanLimit: Int
    ) async -> [Row]? {
        guard !Task.isCancelled, !DeckUserDefaults.securityModeEnabled,
              let generation = dbPathLock.withLock({ snapshotSearchGeneration }) else { return nil }

        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let task = Task.detached(priority: .userInitiated) { () -> [Row]? in
            guard let projection = try? await self.asyncOnDBReadQueue({
                try self.projectSearchFallback(filter: filter, scanLimit: scanLimit, generation: generation, cancelled: cancelled)
            }), !Task.isCancelled else { return nil }

            let rankedIDs = SearchService.shared.searchUniqueIds(
                query: query, within: projection.snapshots, mode: mode, cachePreparedText: false
            )
            guard !Task.isCancelled else { return nil }
            let orderedIDs = rankedIDs.compactMap { projection.idsByUnique[$0] }
            let dataVersion = projection.dataVersion
            let projectedCount = projection.snapshots.count
            return try? await self.asyncOnDBReadQueue {
                try self.hydrateRankedSearchFallback(
                    orderedIDs, filter: filter, scanLimit: scanLimit, projectedCount: projectedCount,
                    generation: generation, dataVersion: dataVersion, cancelled: cancelled
                )
            }
        }
        let rows = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            cancelled.withLock { $0 = true }
            task.cancel()
        }

        guard !Task.isCancelled, !DeckUserDefaults.securityModeEnabled,
              dbPathLock.withLock({ snapshotSearchGeneration }) == generation else { return nil }
        return rows
    }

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
