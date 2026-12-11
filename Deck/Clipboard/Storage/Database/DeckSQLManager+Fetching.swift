// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
import SQLite3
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
                query = query.filter(RowCursor(timestamp: beforeTimestamp, id: beforeId).olderRows)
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

    nonisolated func finalizeReaderCachedStatements() {
        if let stmt = readerReadPreviewDataStatement {
            sqlite3_finalize(stmt)
            readerReadPreviewDataStatement = nil
        }
        if let stmt = readerRankedFallbackStatement {
            sqlite3_finalize(stmt)
            readerRankedFallbackStatement = nil
        }
    }

    private nonisolated static let readPreviewDataSQL =
        "SELECT preview_data, is_encrypted FROM ClipboardHistory WHERE id = ? LIMIT 1"

    private nonisolated func readRawPreviewData(
        on db: Connection,
        forItemId id: Int64,
        cachedStatement: inout OpaquePointer?
    ) -> (data: Data, encrypted: Bool)? {
        let stmt: OpaquePointer
        if let existing = cachedStatement {
            stmt = existing
        } else {
            var prepared: OpaquePointer?
            guard sqlite3_prepare_v3(
                db.handle,
                Self.readPreviewDataSQL,
                -1,
                UInt32(SQLITE_PREPARE_PERSISTENT),
                &prepared,
                nil
            ) == SQLITE_OK, let prepared else { return nil }
            cachedStatement = prepared
            stmt = prepared
        }
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        guard sqlite3_bind_int64(stmt, 1, id) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW,
              sqlite3_column_type(stmt, 0) != SQLITE_NULL else { return nil }
        let byteCount = Int(sqlite3_column_bytes(stmt, 0))
        guard byteCount > 0, let rawBytes = sqlite3_column_blob(stmt, 0) else { return nil }
        let data = Data(bytes: rawBytes, count: byteCount)
        let encrypted = sqlite3_column_int(stmt, 1) != 0
        return (data, encrypted)
    }

    /// Reads only `preview_data` for a single item on demand (for visible viewport hydration),
    /// using a persistent prepared statement on the read-only SQLite connection and zero intermediate `[UInt8]` copy.
    @concurrent nonisolated func readPreviewData(forItemId id: Int64) async -> Data? {
        guard !Task.isCancelled else { return nil }
        let generation = currentStorageGeneration
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            let raw: (data: Data, encrypted: Bool)? = await withReadDBAsync { db, _ in
                guard !cancelled.withLock({ $0 }),
                      self.currentStorageGeneration == generation else { return nil }
                if DispatchQueue.getSpecific(key: self.dbReadQueueKey) != nil, self.readerDb === db {
                    return self.readRawPreviewData(on: db, forItemId: id, cachedStatement: &self.readerReadPreviewDataStatement)
                }
                var ephemeral: OpaquePointer?
                defer { if let ephemeral { sqlite3_finalize(ephemeral) } }
                return self.readRawPreviewData(on: db, forItemId: id, cachedStatement: &ephemeral)
            } ?? nil
            guard !Task.isCancelled, let raw, currentStorageGeneration == generation else { return nil }
            guard raw.encrypted || DeckUserDefaults.securityModeEnabled else { return raw.data }
            let key = await SecurityService.loadSearchKey()
            guard !Task.isCancelled, currentStorageGeneration == generation else { return nil }
            return key.flatMap { SecurityService.decryptWithKeySilently(raw.data, using: $0) } ?? raw.data
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// Synchronous single-item `preview_data` read for non-async callers (updates, transfers, legacy sync thumbnail).
    func readPreviewDataSync(forItemId id: Int64, isEncrypted: Bool? = nil) -> Data? {
        let raw: (data: Data, encrypted: Bool)? = withReadDB { db, _ in
            if DispatchQueue.getSpecific(key: self.dbReadQueueKey) != nil, self.readerDb === db {
                return self.readRawPreviewData(on: db, forItemId: id, cachedStatement: &self.readerReadPreviewDataStatement)
            }
            var ephemeral: OpaquePointer?
            defer { if let ephemeral { sqlite3_finalize(ephemeral) } }
            return self.readRawPreviewData(on: db, forItemId: id, cachedStatement: &ephemeral)
        } ?? nil
        guard let raw else { return nil }
        let shouldDecrypt = raw.encrypted || isEncrypted == true || DeckUserDefaults.securityModeEnabled
        return shouldDecrypt ? decryptData(raw.data, force: true) : raw.data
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
