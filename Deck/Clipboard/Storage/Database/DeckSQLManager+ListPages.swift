// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
import os.lock

extension DeckSQLManager {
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
            Col.previewDataLength,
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

    nonisolated struct RowCursor: Sendable, Equatable {
        let timestamp: Int64
        let id: Int64

        var olderRows: SQLite.Expression<Bool> {
            SQLite.Expression<Bool>("(timestamp, id) < (?, ?)", [timestamp, id])
        }

        var newerRows: SQLite.Expression<Bool> {
            SQLite.Expression<Bool>("(timestamp, id) > (?, ?)", [timestamp, id])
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
            query = query
                .filter(cursor.newerRows)
                .order(Col.ts.asc, Col.id.asc)
                .limit(safeLimit)
            return Array(try db.prepare(query))
        } ?? []
    }
}
