// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
@preconcurrency import SQLite
import SQLite3
import Darwin
import Accelerate
import CryptoKit
import os.lock

extension DeckSQLManager {
    // MARK: - List-mode Queries (avoid loading large blobs)

    /// Lightweight list-mode query:
    /// - projects `data` (large content as empty BLOB) so large blobs are not materialized into Swift Data
    /// - keeps the UI ordering: timestamp DESC, id DESC
    nonisolated func listModeBaseQuery(table: Table, includeRepresentations: Bool = false) -> Table {
        let representations: any Expressible =
            includeRepresentations ? Col.clipboardRepresentations : Col.hasClipboardRepresentations
        return table.select(
            Col.id,
            Col.uniqueId,
            Col.type,
            Col.itemType,
            listModeProjectedDataExpr,
            Col.previewData,
            Col.ts,
            Col.appPath,
            Col.appName,
            Col.customTitle,
            Col.sourceAnchor,
            Col.searchText,
            Col.length,
            Col.tagId,
            Col.blobPath,
            Col.isTemporary,
            Col.isEncrypted,
            Col.receivedFromLan,
            representations
        )
    }

    struct RowCursor: Sendable, Equatable {
        let timestamp: Int64
        let id: Int64

        fileprivate nonisolated var olderRows: SQLite.Expression<Bool> {
            SQLite.Expression<Bool>("(timestamp, id) < (?, ?)", [timestamp, id])
        }
    }

    nonisolated func cursor(from row: Row?) -> RowCursor? {
        guard let row else { return nil }
        guard let ts = try? row.get(Col.ts), let id = try? row.get(Col.id) else { return nil }
        return RowCursor(timestamp: ts, id: id)
    }

    func cursor(from item: ClipboardItem?) -> RowCursor? {
        guard let item, let id = item.id else { return nil }
        return RowCursor(timestamp: item.timestamp, id: id)
    }

    /// Cursor-based pagination for the main list (keyset pagination).
    /// - This avoids OFFSET scans which get slower as the list grows.
    nonisolated func fetchListPage(
        filter: SQLite.Expression<Bool>? = nil,
        limit: Int,
        cursor: RowCursor? = nil
    ) async -> [Row] {
        guard !Task.isCancelled else { return [] }

        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let rows: [Row] = await withTaskCancellationHandler {
            await withReadDBAsync { db, table in
                guard !cancelled.withLock({ $0 }) else { return [] }
                var query = self.listModeBaseQuery(table: table)

                if let f = filter { query = query.filter(f) }
                if let cursor { query = query.filter(cursor.olderRows) }

                query = query.order(Col.ts.desc, Col.id.desc).limit(limit)
                return Array(try db.prepare(query))
            } ?? []
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        return Task.isCancelled ? [] : rows
    }

    nonisolated func fetchFirstListPage(forTypes types: [String], limit: Int) async -> [Row] {
        let distinctTypes = Set(types)
        guard distinctTypes.count > 1, limit > 0,
              distinctTypes.allSatisfy({ ClipItemType(rawValue: $0) != nil }) else {
            return await fetchListPage(filter: types.contains(Col.itemType), limit: limit)
        }

        // A row after the first `limit` of its own type cannot reach the first `limit` overall.
        // Sort only indexed IDs and timestamps, then project payloads for the winners.
        let candidates = Array(repeating: """
            SELECT id, timestamp FROM (
                SELECT id, timestamp FROM ClipboardHistory
                WHERE item_type = ? ORDER BY timestamp DESC, id DESC LIMIT ?
            )
            """, count: distinctTypes.count).joined(separator: " UNION ALL ")
        var bindings: [Binding?] = []
        bindings.reserveCapacity(distinctTypes.count * 2 + 1)
        for type in distinctTypes {
            bindings.append(type)
            bindings.append(Int64(limit))
        }
        bindings.append(Int64(limit))
        let filter = SQLite.Expression<Bool>("""
            id IN (
                SELECT id FROM (\(candidates)) ORDER BY timestamp DESC, id DESC LIMIT ?
            )
            """, bindings)
        return await fetchListPage(filter: filter, limit: limit)
    }

    @concurrent
    nonisolated func prepareSemanticCandidates(
        in rows: [Row], securityMode: Bool,
        isCurrent: @Sendable () -> Bool,
        loadKey: @Sendable () async -> SymmetricKey? = SecurityService.loadSearchKey
    ) async -> [SemanticSearchService.RankCandidate] {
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
        let text: String
        let appName: String
        let title: String?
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
        let query = Table("ClipboardHistory").select(Col.id, Col.searchText, Col.appName, Col.customTitle, Col.isEncrypted)
        let result = await readHybridSearchSnapshot(query, ids: ids, filter: filter, generation: generation) { row -> HybridSearchEntry? in
            guard try !row.get(Col.isEncrypted) else { return nil }
            return try HybridSearchEntry(
                id: row.get(Col.id), text: row.get(Col.searchText), appName: row.get(Col.appName),
                title: ClipboardItem.normalizedCustomTitle(row.get(Col.customTitle))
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
        query: String,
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
        var rankedQuery = table.select(Col.id, Col.uniqueId, Col.ts, Col.searchText, Col.appName, Col.customTitle, Col.isEncrypted)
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
                appName: row.get(Col.appName)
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

    /// Fetches the oldest page under the current filter (`timestamp ASC, id ASC`), jumping to the list tail without an OFFSET scan.
    func fetchListTailPage(
        filter: SQLite.Expression<Bool>? = nil,
        limit: Int
    ) async -> [Row] {
        guard !Task.isCancelled else { return [] }
        let safeLimit = max(1, limit)

        return await withReadDBAsync { db, table in
            var query = self.listModeBaseQuery(table: table)
            if let f = filter { query = query.filter(f) }
            query = query.order(Col.ts.asc, Col.id.asc).limit(safeLimit)
            return Array(try db.prepare(query))
        } ?? []
    }

    /// Fetches the adjacent page toward newer items from the start of the current window.
    /// The list displays `timestamp DESC, id DESC`; this queries `ASC` after the cursor, and the caller reverses and prepends it.
    func fetchListNewerPage(
        filter: SQLite.Expression<Bool>? = nil,
        limit: Int,
        cursor: RowCursor
    ) async -> [Row] {
        guard !Task.isCancelled else { return [] }
        let safeLimit = max(1, limit)

        return await withReadDBAsync { db, table in
            var query = self.listModeBaseQuery(table: table)
            if let f = filter { query = query.filter(f) }
            let cursorFilter = (Col.ts > cursor.timestamp) || (Col.ts == cursor.timestamp && Col.id > cursor.id)
            query = query
                .filter(cursorFilter)
                .order(Col.ts.asc, Col.id.asc)
                .limit(safeLimit)
            return Array(try db.prepare(query))
        } ?? []
    }

    private func buildFTSQuery(from keyword: String, useTrigram: Bool) -> String {
        let terms = keyword
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .filter { !useTrigram || $0.count >= ftsTrigramMinQueryLength }
            .map { term -> String in
                let escaped = term
                    .replacingOccurrences(of: "\"", with: "\"\"")
                    .replacingOccurrences(of: "*", with: "")
                if useTrigram {
                    return "\"\(escaped)\""
                }
                return "\"\(escaped)\"*"
            }

        return terms.joined(separator: " OR ")
    }

    private func containsCJKCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            // CJK Unified Ideographs and extensions
            (0x4E00...0x9FFF).contains(scalar.value) ||   // CJK Unified
            (0x3400...0x4DBF).contains(scalar.value) ||   // CJK Extension A
            (0x20000...0x2A6DF).contains(scalar.value) || // CJK Extension B
            (0x3000...0x303F).contains(scalar.value) ||   // CJK Symbols
            (0x3040...0x309F).contains(scalar.value) ||   // Hiragana
            (0x30A0...0x30FF).contains(scalar.value) ||   // Katakana
            (0xAC00...0xD7AF).contains(scalar.value)      // Korean Hangul
        }
    }

    private func runFTSQuery(_ ftsQuery: String, limit: Int) async -> [Int64] {
        await runFTSQuery(ftsQuery, typeFilter: nil, tagId: nil, limit: limit)
    }

    private func runFTSQuery(
        _ ftsQuery: String,
        typeFilter: [String]?,
        tagId: Int?,
        limit: Int
    ) async -> [Int64] {
        let safeLimit = max(1, limit)
        return await withReadDBAsync { db, _ in
            let hasFilters = (typeFilter?.isEmpty == false) || (tagId != nil && tagId != -1)
            if !hasFilters {
                let sql = """
                    SELECT h.id
                    FROM ClipboardHistory_fts
                    JOIN ClipboardHistory h ON h.id = ClipboardHistory_fts.rowid
                    WHERE ClipboardHistory_fts MATCH ?
                      AND h.is_encrypted = 0
                    ORDER BY h.timestamp DESC, h.id DESC
                    LIMIT ?
                """
                let stmt = try db.prepare(sql).bind(ftsQuery, safeLimit)
                var ids: [Int64] = []
                ids.reserveCapacity(safeLimit)
                while let row = try stmt.failableNext() {
                    if let id = self.bindingToInt64(row[0]) {
                        ids.append(id)
                    }
                }
                return ids
            }

            var filters = [
                "h.is_encrypted = 0"
            ]
            var bindings: [Binding?] = [ftsQuery, safeLimit]

            if let types = typeFilter, !types.isEmpty {
                let placeholders = Array(repeating: "?", count: types.count).joined(separator: ",")
                filters.append("h.item_type IN (\(placeholders))")
                for type in types {
                    bindings.append(type)
                }
            }

            if let tagId, tagId != -1 {
                filters.append("h.tag_id = ?")
                bindings.append(tagId)
            }

            bindings.append(safeLimit)
            let sql = """
                WITH fts_ids(rowid) AS (
                    SELECT rowid
                    FROM ClipboardHistory_fts
                    WHERE ClipboardHistory_fts MATCH ?
                    ORDER BY rowid DESC
                    LIMIT ?
                )
                SELECT h.id
                FROM fts_ids
                JOIN ClipboardHistory h ON h.id = fts_ids.rowid
                WHERE \(filters.joined(separator: " AND "))
                ORDER BY h.timestamp DESC, h.id DESC
                LIMIT ?
            """
            let stmt = try db.prepare(sql).bind(bindings)
            var ids: [Int64] = []
            ids.reserveCapacity(safeLimit)
            while let row = try stmt.failableNext() {
                if let id = self.bindingToInt64(row[0]) {
                    ids.append(id)
                }
            }
            return ids
        } ?? []
    }

    private nonisolated func escapeForLike(_ keyword: String) -> String {
        var escaped = keyword
        escaped = escaped.replacingOccurrences(of: "\\", with: "\\\\")
        escaped = escaped.replacingOccurrences(of: "%", with: "\\%")
        escaped = escaped.replacingOccurrences(of: "_", with: "\\_")
        return escaped
    }

    func searchWithSQLLikeRows(
        keyword: String,
        typeFilter: [String]? = nil,
        tagId: Int? = nil,
        limit: Int
    ) async -> [Row] {
        let ids = await searchWithSQLLikeIds(
            keyword: keyword,
            typeFilter: typeFilter,
            tagId: tagId,
            limit: limit
        )
        return await fetchRowsForIds(ids, typeFilter: typeFilter, tagId: tagId)
    }

    @concurrent nonisolated func searchWithSQLLikeIds(
        keyword: String,
        typeFilter: [String]?,
        tagId: Int?,
        limit: Int
    ) async -> [Int64] {
        guard !Task.isCancelled else { return [] }
        let escaped = escapeForLike(keyword)
        let itemTypes = typeFilter ?? []
        let tag = tagId == -1 ? nil : tagId

        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let ids: [Int64] = await withTaskCancellationHandler {
            await withReadDBAsync { db, _ -> [Int64] in
                guard !cancelled.withLock({ $0 }) else { return [] }
                guard DispatchQueue.getSpecific(key: self.dbReadQueueKey) != nil else {
                    return try self.runLiteralSearch(db, escaped: escaped, itemTypes: itemTypes, tag: tag, limit: limit)
                }
                return try self.searchLiteralOnReader(db, keyword: keyword, escaped: escaped, itemTypes: itemTypes, tag: tag, limit: limit)
            } ?? []
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        return Task.isCancelled ? [] : ids
    }

    private nonisolated func searchLiteralOnReader(
        _ db: Connection, keyword: String, escaped: String, itemTypes: [String], tag: Int?, limit: Int
    ) throws -> [Int64] {
        guard vecSearchAllowed, (1...256).contains(limit), (1...256).contains(escaped.utf8.count),
              !keyword.utf8.contains(0), itemTypes.count <= 16, itemTypes.allSatisfy({ $0.utf8.count <= 64 }),
              let generation = dbPathLock.withLock({ snapshotSearchGeneration }) else {
            completedLiteralSearch = nil
            return try runLiteralSearch(db, escaped: escaped, itemTypes: itemTypes, tag: tag, limit: limit)
        }

        let dataVersion = try db.scalar("PRAGMA data_version") as? Int64
        if let prior = completedLiteralSearch,
           prior.generation == generation, prior.dataVersion == dataVersion, prior.tagId == tag,
           itemTypes.elementsEqual(prior.itemTypes, by: { $0.utf8.elementsEqual($1.utf8) }),
           keyword.utf8.starts(with: prior.keyword.utf8), escaped.utf8.starts(with: prior.escaped.utf8) {
            let refined: [Int64]
            if keyword.utf8.elementsEqual(prior.keyword.utf8) || prior.ids.isEmpty {
                refined = Array(prior.ids.prefix(limit))
            } else {
                refined = try runLiteralSearch(db, escaped: escaped, itemTypes: itemTypes, tag: tag,
                                               limit: limit, restrictingTo: prior.ids)
            }
            // A writer may have committed between checking the version and reading the subset.
            if try db.scalar("PRAGMA data_version") as? Int64 == prior.dataVersion,
               dbPathLock.withLock({ snapshotSearchGeneration }) == generation, vecSearchAllowed {
                return refined
            }
        }

        completedLiteralSearch = nil
        let ids = try runLiteralSearch(db, escaped: escaped, itemTypes: itemTypes, tag: tag, limit: limit)
        // A capped result cannot prove that older matches are absent for a longer query.
        if ids.count < limit, let dataVersion, try db.scalar("PRAGMA data_version") as? Int64 == dataVersion,
           dbPathLock.withLock({ snapshotSearchGeneration }) == generation, vecSearchAllowed {
            completedLiteralSearch = CompletedLiteralSearch(keyword: keyword, escaped: escaped, itemTypes: itemTypes,
                                                            tagId: tag, generation: generation, dataVersion: dataVersion, ids: ids)
        }
        return ids
    }

    private nonisolated func runLiteralSearch(
        _ db: Connection, escaped: String, itemTypes: [String], tag: Int?, limit: Int, restrictingTo candidateIDs: [Int64]? = nil
    ) throws -> [Int64] {
        let pattern = "%\(escaped)%"
        var filters = [
            "(search_text LIKE ? ESCAPE '\\' OR app_name LIKE ? ESCAPE '\\' OR IFNULL(custom_title, '') LIKE ? ESCAPE '\\')"
        ]
        var bindings: [Binding?] = [pattern, pattern, pattern]

        if !itemTypes.isEmpty {
            let placeholders = Array(repeating: "?", count: itemTypes.count).joined(separator: ",")
            filters.append("item_type IN (\(placeholders))")
            for type in itemTypes { bindings.append(type) }
        }
        if let tag {
            filters.append("tag_id = ?")
            bindings.append(tag)
        }
        if let candidateIDs {
            let placeholders = Array(repeating: "?", count: candidateIDs.count).joined(separator: ",")
            filters.append("id IN (\(placeholders))")
            for id in candidateIDs { bindings.append(id) }
        }

        bindings.append(limit)
        // The subset is already small. Avoid scanning the scope's timestamp index just to preserve ordering.
        let source = candidateIDs == nil ? "ClipboardHistory" : "ClipboardHistory NOT INDEXED"
        let statement = try db.prepare("""
            SELECT id FROM \(source)
            WHERE \(filters.joined(separator: " AND "))
            ORDER BY timestamp DESC, id DESC
            LIMIT ?
        """).bind(bindings)
        var ids: [Int64] = []
        ids.reserveCapacity(max(0, limit))
        while let row = try statement.failableNext() {
            if let id = bindingToInt64(row[0]) { ids.append(id) }
        }
        return ids
    }

    /// Fast full-text search using FTS5
    /// Returns row IDs matching the search term
    func searchFTS(
        keyword: String,
        typeFilter: [String]? = nil,
        tagId: Int? = nil,
        limit: Int = 50
    ) async -> [Int64] {
        while let plan = await prepareFTSSearch(keyword) {
            let ids = await searchFTS(plan, typeFilter: typeFilter, tagId: tagId, limit: limit)
            if let scope = plan.encryptedScope, encryptedSearchCache.scope != scope { return [] }
            if plan.isEncrypted == DeckUserDefaults.securityModeEnabled { return ids }
        }
        return []
    }

    private enum FTSSearchPlan: Equatable {
        case indexed(String)
        case literal(String)
        case encrypted(String, scope: UInt64)

        var encryptedScope: UInt64? {
            if case .encrypted(_, let scope) = self { return scope }
            return nil
        }

        var isEncrypted: Bool { encryptedScope != nil }
    }

    private func prepareFTSSearch(_ keyword: String) async -> FTSSearchPlan? {
        guard !Task.isCancelled, !keyword.isEmpty else { return nil }
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = encryptedSearchScope
        if let scope, dbPathLock.withLock({ snapshotSearchGeneration != nil }) {
            return .encrypted(trimmed, scope: scope)
        }

        guard let usesTrigram = await ftsTokenizerMode(), !Task.isCancelled,
              isEncryptedSearchScopeCurrent(scope) else { return nil }
        if let currentScope = encryptedSearchScope {
            return .encrypted(trimmed, scope: currentScope)
        }
        if !usesTrigram, containsCJKCharacters(trimmed) {
            return .literal(trimmed)
        }

        let query = buildFTSQuery(from: trimmed, useTrigram: usesTrigram)
        if !query.isEmpty { return .indexed(query) }
        return usesTrigram ? .literal(trimmed) : nil
    }

    private nonisolated func ftsTokenizerMode() async -> Bool? {
        try? await asyncOnDBQueue { () -> Bool? in
            guard self.db != nil else { return nil }
            return self.ftsUsesTrigram
        }
    }

    private func searchFTS(_ plan: FTSSearchPlan, typeFilter: [String]?, tagId: Int?, limit: Int) async -> [Int64] {
        guard !Task.isCancelled, plan.isEncrypted == DeckUserDefaults.securityModeEnabled else { return [] }
        switch plan {
        case .indexed(let query):
            return await runFTSQuery(query, typeFilter: typeFilter, tagId: tagId, limit: limit)
        case .literal(let keyword):
            return await searchWithSQLLikeIds(keyword: keyword, typeFilter: typeFilter, tagId: tagId, limit: limit)
        case .encrypted(let keyword, let scope):
            return await searchEncrypted(keyword: keyword, typeFilter: typeFilter, tagId: tagId, limit: limit, scope: scope)
        }
    }

    /// Search ciphertext fields in recency order using bounded batches.
    private func searchEncrypted(
        keyword: String,
        typeFilter: [String]?,
        tagId: Int?,
        limit: Int,
        scope: UInt64
    ) async -> [Int64] {
        var matchingIds: [Int64] = []
        let lowercasedKeyword = keyword.lowercased()

        let batchSize = 500
        // Keyset pagination on a (timestamp,id) cursor; OFFSET gets slower on large tables (SQLite scans and discards the offset rows).
        var cursor: RowCursor? = nil
        var scanned = 0
        let maxScan = min(max(5000, limit * 200), 20000)

        while matchingIds.count < limit && scanned < maxScan {
            guard !Task.isCancelled, let revision = encryptedSearchCache.revision(in: scope) else { return [] }

            let rows: [Row] = await withReadDBAsync { db, table in
                var query = table
                    .select(Col.id, Col.ts, Col.searchText, Col.appName, Col.customTitle)
                    .order(Col.ts.desc, Col.id.desc)
                    .limit(batchSize)

                if let cursor { query = query.filter(cursor.olderRows) }

                if let types = typeFilter, !types.isEmpty {
                    query = query.filter(types.contains(Col.itemType))
                }

                if let tagId = tagId, tagId != -1 {
                    query = query.filter(Col.tagId == tagId)
                }

                return Array(try db.prepare(query))
            } ?? []

            if rows.isEmpty { break }

            cursor = self.cursor(from: rows.last)

            guard let matches = await encryptedSearchCache.matchingIDs(
                in: rows, keyword: lowercasedKeyword, limit: limit - matchingIds.count,
                scope: scope, revision: revision, firstRowIndex: scanned, loadKey: SecurityService.loadSearchKey
            ) else { return [] }
            matchingIds.append(contentsOf: matches)

            scanned += rows.count
            if rows.count < batchSize { break }
        }

        if scanned >= maxScan && matchingIds.count < limit {
            await log.info("Security mode search reached scan limit (\(maxScan) items), results may be incomplete")
        }

        return !Task.isCancelled && encryptedSearchCache.scope == scope ? matchingIds : []
    }

    /// Search using FTS5 and return full ClipboardItem objects
    func searchWithFTS(
        keyword: String,
        typeFilter: [String]? = nil,
        tagId: Int? = nil,
        limit: Int = 50
    ) async -> [Row] {
        guard !Task.isCancelled, !keyword.isEmpty else { return [] }
        let hasFilters = (typeFilter?.isEmpty == false) || (tagId != nil && tagId != -1)
        let maxLimit = min(max(limit * 20, 2000), 5000)

        var previousPlan: FTSSearchPlan?
        var searchLimit = 0
        var matchingIds: [Int64] = []
        var rows: [Row] = []
        while true {
            guard let plan = await prepareFTSSearch(keyword) else { return [] }

            // Only expand the candidate window for real FTS searches. Fallback paths
            // (security-mode in-memory search and SQL LIKE) already apply type/tag
            // filters while scanning, so increasing the limit just repeats expensive
            // work without discovering a later FTS candidate page.
            let shouldExpandCandidateWindow: Bool
            if case .indexed = plan {
                shouldExpandCandidateWindow = hasFilters
            } else {
                shouldExpandCandidateWindow = false
            }
            if plan != previousPlan {
                searchLimit = shouldExpandCandidateWindow ? max(limit * 2, limit) : max(1, limit)
                previousPlan = plan
            }
            matchingIds = await searchFTS(
                plan,
                typeFilter: shouldExpandCandidateWindow ? nil : typeFilter,
                tagId: shouldExpandCandidateWindow ? nil : tagId,
                limit: searchLimit
            )
            if let scope = plan.encryptedScope, encryptedSearchCache.scope != scope { return [] }
            rows = await fetchRowsForIds(matchingIds, typeFilter: typeFilter, tagId: tagId)
            if let scope = plan.encryptedScope, encryptedSearchCache.scope != scope { return [] }
            if plan.isEncrypted != DeckUserDefaults.securityModeEnabled {
                previousPlan = nil
                continue
            }

            if !shouldExpandCandidateWindow ||
                rows.count >= limit ||
                matchingIds.count < searchLimit ||
                searchLimit >= maxLimit {
                break
            }
            searchLimit = min(searchLimit * 2, maxLimit)
        }
        guard rows.count > 1 else { return rows }

        var rowsById: [Int64: Row] = [:]
        rowsById.reserveCapacity(rows.count)
        for row in rows {
            if let id = try? row.get(Col.id) {
                rowsById[id] = row
            }
        }

        var ordered: [Row] = []
        ordered.reserveCapacity(min(limit, matchingIds.count))
        for id in matchingIds {
            guard let row = rowsById[id] else { continue }
            ordered.append(row)
            if ordered.count >= limit { break }
        }
        return ordered
    }

    private func fetchRowsForIds(
        _ ids: [Int64],
        typeFilter: [String]?,
        tagId: Int?
    ) async -> [Row] {
        guard !ids.isEmpty else { return [] }

        // Chunked to stay under SQLite's variable limit
        let chunkSize = 900
        var rows: [Row] = []
        rows.reserveCapacity(ids.count)
        var start = 0
        while start < ids.count {
            guard !Task.isCancelled else { break }
            let end = min(start + chunkSize, ids.count)
            let chunk = Array(ids[start..<end])
            let chunkRows: [Row] = await withReadDBAsync { db, table in
                var query = self.listModeBaseQuery(table: table).filter(chunk.contains(Col.id))

                if let types = typeFilter, !types.isEmpty {
                    query = query.filter(types.contains(Col.itemType))
                }

                if let tagId = tagId, tagId != -1 {
                    query = query.filter(Col.tagId == tagId)
                }

                return Array(try db.prepare(query))
            } ?? []
            rows.append(contentsOf: chunkRows)
            start = end
        }
        return rows
    }
    
    func fetchAll(limit: Int = 10000, offset: Int = 0, loadFullData: Bool = false) async -> [ClipboardItem] {
        let rows: [Row] = await withReadDBAsync { db, table in
            let query = table.order(Col.ts.desc).limit(limit, offset: offset)
            return Array(try db.prepare(query))
        } ?? []
        return rows.compactMap { rowToClipboardItem($0, loadFullData: loadFullData) }
    }

    func fetchAllBeforeCursor(
        limit: Int = 10000,
        beforeTimestamp: Int64? = nil,
        beforeId: Int64? = nil,
        loadFullData: Bool = false
    ) async -> [ClipboardItem] {
        let rows: [Row] = await withReadDBAsync { db, table in
            var query = table
            if let beforeTimestamp, let beforeId {
                let cursorFilter = (Col.ts < beforeTimestamp) || (Col.ts == beforeTimestamp && Col.id < beforeId)
                query = query.filter(cursorFilter)
            }
            query = query.order(Col.ts.desc, Col.id.desc).limit(limit)
            return Array(try db.prepare(query))
        } ?? []
        return rows.compactMap { rowToClipboardItem($0, loadFullData: loadFullData) }
    }

    struct ExportRow: Sendable {
        let id: Int64
        let uniqueId: String
        let pasteboardType: String
        let itemType: String
        let data: Data
        let previewData: Data?
        let representationData: Data?
        let timestamp: Int64
        let appPath: String
        let appName: String
        let customTitle: String?
        let sourceAnchor: SourceAnchor?
        let searchText: String
        let contentLength: Int
        let tagId: Int
        let isTemporary: Bool
        let receivedFromLAN: Bool
        let blobPath: String?
    }

    /// Export-only row mapper.
    ///
    /// This intentionally avoids constructing `ClipboardItem`: its initializer
    /// re-detects item type and runs SmartTextService heuristics, which is useful
    /// for capture/UI but pure overhead when rows already contain persisted
    /// metadata. Export still loads full payload bytes (including blobs) and
    /// decrypts only the fields that can be encrypted on disk.
    func fetchExportRowsBeforeCursor(
        limit: Int = 10000,
        beforeTimestamp: Int64? = nil,
        beforeId: Int64? = nil
    ) async -> [ExportRow] {
        let rows: [Row] = await withReadDBAsync { db, table in
            var query = table.select(
                Col.id,
                Col.uniqueId,
                Col.type,
                Col.itemType,
                Col.data,
                Col.previewData,
                Col.ts,
                Col.appPath,
                Col.appName,
                Col.customTitle,
                Col.sourceAnchor,
                Col.searchText,
                Col.length,
                Col.tagId,
                Col.blobPath,
                Col.isTemporary,
                Col.isEncrypted,
                Col.receivedFromLan,
                Col.clipboardRepresentations
            )
            if let beforeTimestamp, let beforeId {
                let cursorFilter = (Col.ts < beforeTimestamp) || (Col.ts == beforeTimestamp && Col.id < beforeId)
                query = query.filter(cursorFilter)
            }
            query = query.order(Col.ts.desc, Col.id.desc).limit(limit)
            return Array(try db.prepare(query))
        } ?? []

        let generatedUniqueIds = generatedUniqueIdsForLegacyExportRows(rows)
        let resolvedGeneratedUniqueIds = await persistGeneratedUniqueIdsForExport(generatedUniqueIds)
        return rows.compactMap { exportRow(from: $0, generatedUniqueIds: resolvedGeneratedUniqueIds) }
    }

    private func exportRow(from row: Row, generatedUniqueIds: [Int64: String]) -> ExportRow? {
        do {
            let id = try row.get(Col.id)
            let storedUniqueId = try row.get(Col.uniqueId)
            let uniqueId: String
            if storedUniqueId.isEmpty {
                uniqueId = generatedUniqueIds[id] ?? stablePendingUniqueId(for: id)
            } else {
                uniqueId = storedUniqueId
            }

            let type = try row.get(Col.type)
            let itemType = try row.get(Col.itemType)
            let rawData = try row.get(Col.data)
            let rawPreviewData = try row.get(Col.previewData)
            let timestamp = try row.get(Col.ts)
            let appPath = try row.get(Col.appPath)
            let rawAppName = try row.get(Col.appName)
            let rawCustomTitle = (try? row.get(Col.customTitle)) ?? nil
            let rawSourceAnchor = (try? row.get(Col.sourceAnchor)) ?? nil
            let rawSearchText = try row.get(Col.searchText)
            let contentLength = try row.get(Col.length)
            let tagId = try row.get(Col.tagId)
            let blobPath = try row.get(Col.blobPath)
            let rawIsTemporary = (try? row.get(Col.isTemporary)) ?? false
            let isEncrypted = (try? row.get(Col.isEncrypted)) ?? DeckUserDefaults.securityModeEnabled
            let receivedFromLAN = (try? row.get(Col.receivedFromLan)) ?? false
            let isTemporary = tagId == DeckTag.importantTagId ? false : rawIsTemporary

            let previewData = rawPreviewData.map { decryptData($0, force: isEncrypted) }
            let data: Data
            if let blobPath, let blobData = BlobStorage.shared.load(path: blobPath) {
                data = blobData
            } else if blobPath != nil, let previewData, !previewData.isEmpty {
                // Preserve the previous export fallback: if a referenced blob is
                // unavailable, the ClipboardItem path exported its lightweight
                // inline preview instead of crashing the whole export.
                data = previewData
            } else {
                data = decryptData(rawData, force: isEncrypted)
            }

            let appName = decryptString(rawAppName, force: isEncrypted)
            let customTitle = rawCustomTitle.map { decryptString($0, force: isEncrypted) }
            let sourceAnchor = SourceAnchor.fromJSON(rawSourceAnchor.map { decryptString($0, force: isEncrypted) })
            let searchText = decryptString(rawSearchText, force: isEncrypted)

            return ExportRow(
                id: id,
                uniqueId: uniqueId,
                pasteboardType: type,
                itemType: itemType,
                data: data,
                previewData: previewData,
                representationData: (try row.get(Col.clipboardRepresentations)).map { decryptData($0, force: isEncrypted) },
                timestamp: timestamp,
                appPath: appPath,
                appName: appName,
                customTitle: customTitle,
                sourceAnchor: sourceAnchor,
                searchText: searchText,
                contentLength: contentLength,
                tagId: tagId,
                isTemporary: isTemporary,
                receivedFromLAN: receivedFromLAN,
                blobPath: blobPath
            )
        } catch {
            log.error("Failed to convert row for export: \(error)")
            return nil
        }
    }

    private nonisolated func generatedUniqueIdsForLegacyExportRows(_ rows: [Row]) -> [Int64: String] {
        var uniqueIdsByRowId: [Int64: String] = [:]
        uniqueIdsByRowId.reserveCapacity(rows.count)

        for row in rows {
            guard let id = try? row.get(Col.id),
                  let storedUniqueId = try? row.get(Col.uniqueId),
                  storedUniqueId.isEmpty else {
                continue
            }
            uniqueIdsByRowId[id] = stablePendingUniqueId(for: id)
        }

        return uniqueIdsByRowId
    }

    private nonisolated func persistGeneratedUniqueIdsForExport(_ uniqueIdsByRowId: [Int64: String]) async -> [Int64: String] {
        guard !uniqueIdsByRowId.isEmpty else { return [:] }

        let result = await withDBAsync {
            guard let db = self.db else {
                return uniqueIdsByRowId
            }

            let updateSQL = "UPDATE ClipboardHistory SET unique_id = ? WHERE id = ? AND unique_id = ''"
            let selectSQL = "SELECT unique_id FROM ClipboardHistory WHERE id = ? LIMIT 1"
            let updateStmt = try db.prepare(updateSQL)
            var resolvedUniqueIds = uniqueIdsByRowId
            var removablePendingUniqueIds: [Int64: String] = [:]
            removablePendingUniqueIds.reserveCapacity(uniqueIdsByRowId.count)

            try db.transaction {
                for (id, generatedUniqueId) in uniqueIdsByRowId.sorted(by: { $0.key < $1.key }) {
                    try updateStmt.run(generatedUniqueId, id)
                    if Int(db.changes) > 0 {
                        resolvedUniqueIds[id] = generatedUniqueId
                        removablePendingUniqueIds[id] = generatedUniqueId
                        continue
                    }

                    // If another maintenance path won the race after the export
                    // read saw an empty unique_id, export the committed DB value
                    // instead of a stale pending UUID.
                    let selectStmt = try db.prepare(selectSQL).bind(id)
                    if let row = try selectStmt.failableNext(),
                       let existingUniqueId = row[0] as? String,
                       !existingUniqueId.isEmpty {
                        resolvedUniqueIds[id] = existingUniqueId
                        removablePendingUniqueIds[id] = generatedUniqueId
                    }
                }
            }

            self.removePendingUniqueIdsIfMatching(removablePendingUniqueIds)
            return resolvedUniqueIds
        }

        return result ?? uniqueIdsByRowId
    }

    func fetchAll(limit: Int = 10000, offset: Int = 0, loadFullData: Bool = false) -> [ClipboardItem] {
        let rows: [Row] = withReadDB { db, table in
            let query = table.order(Col.ts.desc).limit(limit, offset: offset)
            return Array(try db.prepare(query))
        } ?? []
        return rows.compactMap { rowToClipboardItem($0, loadFullData: loadFullData) }
    }
    
    func fetch(id: Int64) async -> Row? {
        return await withReadDBAsync { db, table in
            let query = table.filter(Col.id == id)
            return try db.pluck(query)
        } ?? nil
    }

    func fetchRow(uniqueId: String) async -> Row? {
        return await withReadDBAsync { db, table in
            let query = table.filter(Col.uniqueId == uniqueId).order(Col.ts.desc).limit(1)
            return try db.pluck(query)
        } ?? nil
    }

    func fetchTagId(uniqueId: String) async -> Int? {
        return await withReadDBAsync { db, table in
            let query = table.select(Col.tagId).filter(Col.uniqueId == uniqueId).order(Col.ts.desc).limit(1)
            return try db.pluck(query)?.get(Col.tagId)
        } ?? nil
    }

    /// Ensure a non-empty unique_id for the given item, backfilling legacy rows if needed.
    func ensureNonEmptyUniqueId(for item: ClipboardItem) async -> String {
        if !item.uniqueId.isEmpty { return item.uniqueId }
        guard let id = item.id else { return UUID().uuidString }

        if let row = await fetch(id: id),
           let existing = try? row.get(Col.uniqueId),
           !existing.isEmpty {
            return existing
        }

        let resolvedUniqueId = stablePendingUniqueId(for: id)

        backfillUniqueIdIfNeeded(id: id, uniqueId: resolvedUniqueId)
        return resolvedUniqueId
    }

    /// Fetch the search text for a single item, including deferred list text.
    func fetchSearchText(
        for id: Int64, isEncrypted: Bool? = nil,
        expectedItem: (uniqueId: String, timestamp: Int64, generation: UInt64)? = nil
    ) -> String? {
        if let expectedItem, expectedItem.generation != currentStorageGeneration { return nil }
        let text: String? = withReadDB { db, table in
            var filter = Col.id == id
            if let expectedItem {
                filter = filter && (Col.uniqueId == expectedItem.uniqueId || (Col.uniqueId == "" && Col.ts == expectedItem.timestamp))
            }
            let query = table.select(Col.searchText, Col.isEncrypted).filter(filter).limit(1)
            guard let row = try db.pluck(query) else { return nil }
            let rawText = try row.get(Col.searchText)
            let encrypted = try row.get(Col.isEncrypted)
            // Legacy rows may carry plaintext under the encrypted flag, including Base64 text.
            if expectedItem != nil, encrypted, let sealed = Data(base64Encoded: rawText), sealed.count >= 28 {
                guard let key = SecurityService.shared.existingEncryptionKey() else { return nil }
                guard let plaintext = SecurityService.decryptWithKeySilently(sealed, using: key) else { return rawText }
                return String(data: plaintext, encoding: .utf8)
            }
            return self.decryptString(rawText, force: encrypted || isEncrypted == true)
        } ?? nil
        if let expectedItem, expectedItem.generation != currentStorageGeneration { return nil }
        return text
    }

    func fetchData(for id: Int64, isEncrypted: Bool? = nil) -> Data? {
        return withReadDB { db, table in
            let query = table.select(Col.data).filter(Col.id == id).limit(1)
            guard let row = try db.pluck(query) else { return nil }
            let rawData = try row.get(Col.data)
            let shouldDecrypt = isEncrypted ?? DeckUserDefaults.securityModeEnabled
            return self.decryptData(rawData, force: shouldDecrypt)
        } ?? nil
    }

    private nonisolated func matchesHistoryImageStorage(path: String?, generation: UUID?) -> Bool {
        dbPathLock.withLock { currentDBPath == path && snapshotSearchGeneration == generation }
    }

    @concurrent nonisolated func fetchHistoryImageData(
        for id: Int64, uniqueId: String, timestamp: Int64, path: String?, generation: UUID?
    ) async -> Data? {
        guard !Task.isCancelled, matchesHistoryImageStorage(path: path, generation: generation) else { return nil }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            let payload: (data: Data, encrypted: Bool)? = await withReadDBAsync { db, table in
                guard !cancelled.withLock({ $0 }),
                      self.matchesHistoryImageStorage(path: path, generation: generation) else { return nil }
                let identity = Col.uniqueId == uniqueId || (Col.uniqueId == "" && Col.ts == timestamp)
                let query = table.select(Col.data, Col.isEncrypted).filter(Col.id == id && identity)
                guard let row = try db.pluck(query) else { return nil }
                return (try row.get(Col.data), try row.get(Col.isEncrypted))
            } ?? nil
            guard !Task.isCancelled, let payload,
                  matchesHistoryImageStorage(path: path, generation: generation) else { return nil }
            guard payload.encrypted || DeckUserDefaults.securityModeEnabled else { return payload.data }
            let key = await MainActor.run { () -> SymmetricKey? in
                guard matchesHistoryImageStorage(path: path, generation: generation) else { return nil }
                return SecurityService.shared.getOrCreateEncryptionKey()
            }
            guard !Task.isCancelled, matchesHistoryImageStorage(path: path, generation: generation) else { return nil }
            let data = key.flatMap { SecurityService.decryptWithKeySilently(payload.data, using: $0) } ?? payload.data
            guard !Task.isCancelled, matchesHistoryImageStorage(path: path, generation: generation) else { return nil }
            return data
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    func fetchRepresentations(for id: Int64) -> Data? {
        withReadDB { db, table in
            let query = table.select(Col.clipboardRepresentations, Col.isEncrypted).filter(Col.id == id)
            guard let row = try db.pluck(query), let data = try row.get(Col.clipboardRepresentations) else { return nil }
            return self.decryptData(data, force: try row.get(Col.isEncrypted))
        } ?? nil
    }

    /// Fetches records for many IDs, chunked to stay under SQLite's variable limit.
    func fetchBatch(ids: [Int64]) async -> [Row] {
        guard !ids.isEmpty else { return [] }
        // SQLite's default variable limit is 999; chunk below it
        let chunkSize = 900
        var results: [Row] = []
        results.reserveCapacity(ids.count)

        var start = 0
        while start < ids.count {
            let end = min(start + chunkSize, ids.count)
            let chunk = Array(ids[start..<end])
            let rows: [Row] = await withReadDBAsync { db, table in
                let query = self.listModeBaseQuery(table: table).filter(chunk.contains(Col.id))
                return Array(try db.prepare(query))
            } ?? []
            results.append(contentsOf: rows)
            start = end
        }

        return results
    }

    /// Fetch lightweight list rows by id without adding timestamp ordering.
    /// The caller owns final ordering (e.g. semantic/vector ranking), so this
    /// avoids the extra timestamp sort that `fetchListPage` always performs.
    func fetchRowsByIdsUnordered(ids: [Int64], filter: Expression<Bool>? = nil) async -> [Row] {
        guard !ids.isEmpty else { return [] }
        let chunkSize = 900
        var results: [Row] = []
        results.reserveCapacity(ids.count)

        var start = 0
        while start < ids.count {
            guard !Task.isCancelled else { break }
            let end = min(start + chunkSize, ids.count)
            let chunk = Array(ids[start..<end])
            let rows: [Row] = await withReadDBAsync { db, table in
                var query = self.listModeBaseQuery(table: table).filter(chunk.contains(Col.id))
                if let filter {
                    query = query.filter(filter)
                }
                return Array(try db.prepare(query))
            } ?? []
            results.append(contentsOf: rows)
            start = end
        }

        return results
    }

    func count(typeFilter: [String]? = nil) async -> Int {
        return await withReadDBAsync { db, table in
            var query = table
            if let types = typeFilter, !types.isEmpty {
                query = query.filter(types.contains(Col.itemType))
            }
            return try db.scalar(query.count)
        } ?? 0
    }

    func countHistoryForPresentation() async -> Int {
        await withReadDBAsync { db, table in
            // data_version is local to this connection and omits its own commits.
            guard DispatchQueue.getSpecific(key: self.dbReadQueueKey) != nil,
                  self.readerDb === db,
                  sqlite3_get_autocommit(db.handle) != 0,
                  sqlite3_txn_state(db.handle, "main") == SQLITE_TXN_NONE,
                  let version = try? db.scalar("PRAGMA main.data_version") as? Int64 else {
                return try db.scalar(table.count)
            }
            if let cached = self.readerPresentationCount, cached.dataVersion == version {
                return cached.count
            }

            let count = try db.scalar(table.count)
            if (try? db.scalar("PRAGMA main.data_version") as? Int64) == version {
                self.readerPresentationCount = (version, count)
            }
            return count
        } ?? 0
    }
}
