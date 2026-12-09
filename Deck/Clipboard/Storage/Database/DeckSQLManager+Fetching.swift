// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
import CryptoKit
import os.lock

extension DeckSQLManager {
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

    func fetchAll(limit: Int = 10000, offset: Int = 0, loadFullData: Bool = false) -> [ClipboardItem] {
        let rows: [Row] = withReadDB { db, table in
            let query = table.order(Col.ts.desc).limit(limit, offset: offset)
            return Array(try db.prepare(query))
        } ?? []
        return rows.compactMap { rowToClipboardItem($0, loadFullData: loadFullData) }
    }

    /// Images with a smaller id, the newest first. Nil if the history can't be read.
    func fetchImages(below id: Int64, limit: Int) async -> [ClipboardItem]? {
        let rows: [Row]? = await withReadDBAsync { db, table in
            Array(try db.prepare(
                self.listModeBaseQuery(table: table)
                    .filter(Col.itemType == ClipItemType.image.rawValue && Col.id < id)
                    .order(Col.id.desc).limit(limit)
            ))
        }
        guard let rows else { return nil }
        return await mapRowsToClipboardItems(rows)
    }

    func countImages(below id: Int64) async -> Int {
        await withReadDBAsync { db, table in
            try db.scalar(table.filter(Col.itemType == ClipItemType.image.rawValue && Col.id < id).count)
        } ?? 0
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
}
