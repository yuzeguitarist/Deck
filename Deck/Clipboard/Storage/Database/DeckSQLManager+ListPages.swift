// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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

    /// Where a scan of the history goes on. Outside the list of the panel, every clip has its place by time alone.
    typealias RowCursor = HistoryPlace

    nonisolated func cursor(from row: Row?) -> RowCursor? {
        guard let row else { return nil }
        guard let ts = try? row.get(Col.ts), let id = try? row.get(Col.id) else { return nil }
        return RowCursor(timestamp: ts, id: id)
    }

    /// Rows that follow each other in a list, and whether there are more beyond them.
    nonisolated struct ListWindow {
        var rows: [Row] = []
        var hasNewer = false
        var hasOlder = false
    }

    /// With no cursor the scan starts at the newest or oldest end of the filtered history.
    /// - This avoids OFFSET scans which get slower as the list grows.
    nonisolated func fetchListPage(
        in order: HistoryOrder = .newestFirst,
        filter: SQLite.Expression<Bool>? = nil,
        limit: Int,
        cursor: HistoryPlace? = nil,
        direction: HistoryOrder.Direction = .older
    ) async -> [Row] {
        await readList { db, table in
            try self.listRows(db, table, order.scans(direction, from: cursor), filter: filter, limit: limit, direction: direction)
        } ?? []
    }

    /// What a list opens with: a page that begins with the newest clip, and a page of the clips before it.
    nonisolated func fetchOpeningWindow(in order: HistoryOrder, limit: Int) async -> ListWindow {
        await readList { db, table in
            let newest = try db.pluck(table.select(Col.id, Col.ts, Col.tagId).order(Col.ts.desc, Col.id.desc))
            guard let place = newest.flatMap(order.place) else { return ListWindow() }
            let scans = order.openingScans(at: place)
            let older = try self.listRows(db, table, scans.older, limit: limit + 1, direction: .older)
            let newer = try self.listRows(db, table, scans.newer, limit: limit + 1, direction: .newer)
            return ListWindow(
                rows: newer.prefix(limit).reversed() + older.prefix(limit),
                hasNewer: newer.count > limit, hasOlder: older.count > limit
            )
        } ?? ListWindow()
    }

    /// One snapshot for all scans of a list, so that a clip that moves meanwhile is in exactly one of them.
    private nonisolated func readList<Result>(_ read: @escaping (Connection, Table) throws -> Result) async -> Result? {
        guard !Task.isCancelled else { return nil }
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let result: Result?? = await withTaskCancellationHandler {
            await withReadDBAsync { db, table in
                guard !cancelled.withLock({ $0 }) else { return nil }
                var result: Result?
                try db.transaction(.deferred) { result = try read(db, table) }
                return result
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        return Task.isCancelled ? nil : result ?? nil
    }

    private nonisolated func listRows(
        _ db: Connection, _ table: Table, _ scans: [HistoryOrder.Scan], filter: SQLite.Expression<Bool>? = nil,
        limit: Int, direction: HistoryOrder.Direction
    ) throws -> [Row] {
        var rows: [Row] = []
        for scan in scans where rows.count < limit {
            var query = listModeBaseQuery(table: table)
            if let filter { query = query.filter(filter) }
            switch scan.stretch {
            case .everything: break
            case .important: query = query.filter(Col.tagId == DeckTag.importantTagId)
            case .others: query = query.filter(Col.tagId != DeckTag.importantTagId)
            }
            switch direction {
            case .older:
                if let start = scan.start { query = query.filter(start.olderRows) }
                query = query.order(Col.ts.desc, Col.id.desc)
            case .newer:
                if let start = scan.start { query = query.filter(start.newerRows) }
                query = query.order(Col.ts.asc, Col.id.asc)
            }
            rows += try db.prepare(query.limit(limit - rows.count))
        }
        return rows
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

}

extension HistoryPlace {
    /// By time alone, which is all that one stretch of a list needs.
    nonisolated var olderRows: SQLite.Expression<Bool> {
        SQLite.Expression<Bool>("(timestamp, id) < (?, ?)", [timestamp, id])
    }

    nonisolated var newerRows: SQLite.Expression<Bool> {
        SQLite.Expression<Bool>("(timestamp, id) > (?, ?)", [timestamp, id])
    }
}

extension HistoryOrder {
    nonisolated func place(_ row: Row) -> HistoryPlace? {
        guard let timestamp = try? row.get(Col.ts), let id = try? row.get(Col.id), let tag = try? row.get(Col.tagId) else { return nil }
        return place(isImportant: tag == DeckTag.importantTagId, timestamp: timestamp, id: id)
    }

    func place(_ item: ClipboardItem) -> HistoryPlace {
        place(isImportant: item.isImportant, timestamp: item.timestamp, id: item.id ?? 0)
    }
}
