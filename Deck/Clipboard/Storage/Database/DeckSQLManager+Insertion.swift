// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
@preconcurrency import SQLite
import SQLite3

extension DeckSQLManager {
    nonisolated enum RowOrder {
        case keepPosition
        case insertionOrder
    }

    /// Metadata that may come from the existing row when the same clip is captured again.
    nonisolated struct InsertedRow: Sendable {
        let rowId: Int64
        let tagId: Int
        let isTemporary: Bool
        let customTitle: String?
        let receivedFromLAN: Bool
    }

    nonisolated struct InsertPayload: Sendable {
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
        let sourceAnchor: String?
        let searchText: String
        let contentLength: Int
        let tagId: Int
        let blobPath: String?
        let isTemporary: Bool
        let isEncrypted: Bool
        let receivedFromLAN: Bool
        let searchTextPlain: String
    }

    enum ImportError: LocalizedError {
        case databaseUnavailable
        case payloadPreparationFailed(String)
        case insertFailed(String)

        var errorDescription: String? {
            switch self {
            case .databaseUnavailable:
                return NSLocalizedString("数据库当前不可用。", comment: "Import database unavailable")
            case .payloadPreparationFailed(let uniqueId):
                return String(
                    format: NSLocalizedString("准备导入记录失败：%@", comment: "Import payload preparation failed"),
                    uniqueId
                )
            case .insertFailed(let uniqueId):
                return String(
                    format: NSLocalizedString("写入导入记录失败：%@", comment: "Import insert failed"),
                    uniqueId
                )
            }
        }
    }

    private func makeInsertPayload(
        for item: ClipboardItem,
        dataToStore: Data,
        previewData: Data?,
        blobPath: String?,
        representationData: Data?,
        cipher: HistoryCipher
    ) -> InsertPayload? {
        guard !item.hasRepresentationData || representationData != nil,
              let sealed = sealedColumns(of: item, data: dataToStore, previewData: previewData, representationData: representationData, cipher: cipher)
        else { return nil }

        return InsertPayload(
            uniqueId: item.uniqueId,
            pasteboardType: item.pasteboardType.rawValue,
            itemType: item.itemType.rawValue,
            data: sealed.data,
            previewData: sealed.previewData,
            representationData: sealed.representationData,
            timestamp: item.timestamp,
            appPath: item.appPath,
            appName: sealed.appName,
            customTitle: sealed.customTitle,
            sourceAnchor: sealed.sourceAnchor,
            searchText: sealed.searchText,
            contentLength: item.contentLength,
            tagId: item.tagId,
            blobPath: blobPath,
            isTemporary: item.isTemporary,
            isEncrypted: cipher.isEncrypting,
            receivedFromLAN: item.receivedFromLAN,
            searchTextPlain: item.searchText
        )
    }

    nonisolated func shouldScheduleSemanticEmbedding(for payload: InsertPayload, stored: InsertedRow) -> Bool {
        if stored.receivedFromLAN,
           payload.pasteboardType == PasteboardType.fileURL.rawValue || payload.itemType == ClipItemType.file.rawValue {
            return false
        }
        return true
    }

    func needsBlobLease(for item: ClipboardItem, hasFullData: Bool = true) -> Bool {
        item.blobPath != nil || (hasFullData && (item.itemType == .image || item.isUnsupported)
            && item.data.count > Const.largeBlobThreshold)
    }

    static nonisolated func database(_ db: Connection, matches lease: BlobStorage.LifecycleLease?) -> Bool {
        guard let lease else { return true }
        return database(db, matches: lease.storageDirectory)
    }

    static nonisolated func database(_ db: Connection, matches storageDirectory: URL) -> Bool {
        guard let currentDirectory = databaseStorageDirectory(db) else { return false }
        return currentDirectory.standardizedFileURL.resolvingSymlinksInPath()
            == storageDirectory.standardizedFileURL.resolvingSymlinksInPath()
    }

    func prepareInsertPayload(
        for item: ClipboardItem, lease: BlobStorage.LifecycleLease?, cipher: HistoryCipher, blobStorageID: String? = nil
    ) async -> InsertPayload? {
        let payloadData = item.data
        var dataToStore = payloadData
        var blobPath = item.blobPath
        var previewData = item.resolvedPreviewData()
        let representationData = item.resolvedRepresentationData()

        if item.itemType == .image && payloadData.count > Const.largeBlobThreshold {
            // Large image blobs can be 10s-100s of MB. Persisting them synchronously on the
            // caller's executor (often MainActor via UI-driven insert) causes visible UI stalls.
            // Offload to BlobStorage's IO queue while preserving the exact insert semantics.
            if let lease, let path = await BlobStorage.shared.storeAsync(
                data: payloadData,
                uniqueId: blobStorageID ?? item.uniqueId,
                key: cipher.key,
                lease: lease
            ) {
                blobPath = path

                if previewData?.isEmpty ?? true {
                    previewData = await ClipboardItem.generatePreviewThumbnailDataAsync(from: payloadData, maxSize: 200)
                    await log.debug("Pre-generated thumbnail for large image (\(payloadData.count) bytes)")
                }

                dataToStore = Data()
            }
        } else if item.isUnsupported && payloadData.count > Const.largeBlobThreshold {
            // Unsupported payloads can be large; offload to blob storage to avoid DB bloat.
            if let lease, let path = await BlobStorage.shared.storeAsync(
                data: payloadData,
                uniqueId: blobStorageID ?? item.uniqueId,
                key: cipher.key,
                lease: lease
            ) {
                blobPath = path
                dataToStore = Data()
            }
        } else if item.itemType == .image && payloadData.count > 50 * 1024 && (previewData?.isEmpty ?? true) {
            previewData = await ClipboardItem.generatePreviewThumbnailDataAsync(from: payloadData, maxSize: 200)
            await log.debug("Pre-generated thumbnail for medium image (\(payloadData.count) bytes)")
        }

        return makeInsertPayload(
            for: item,
            dataToStore: dataToStore,
            previewData: previewData,
            blobPath: blobPath,
            representationData: representationData,
            cipher: cipher
        )
    }

    private nonisolated func sqliteError(_ db: Connection, operation: String) -> NSError {
        let message = String(cString: sqlite3_errmsg(db.handle))
        return NSError(domain: "DeckSQLite", code: Int(sqlite3_errcode(db.handle)), userInfo: [
            NSLocalizedDescriptionKey: "\(operation): \(message)"
        ])
    }

    private nonisolated func checkSQLite(_ rc: Int32, db: Connection, operation: String) throws {
        guard rc == SQLITE_OK else {
            throw sqliteError(db, operation: operation)
        }
    }

    nonisolated func finalizeCachedStatements() {
        if let stmt = upsertClipboardHistoryStatement {
            sqlite3_finalize(stmt)
            upsertClipboardHistoryStatement = nil
        }
    }

    private nonisolated var cachedUpsertClipboardHistorySQL: String {
        let tag = "COALESCE(NULLIF(excluded.tag_id, -1), ClipboardHistory.tag_id)"
        return """
        INSERT INTO ClipboardHistory (
            unique_id,
            type,
            item_type,
            data,
            preview_data,
            timestamp,
            app_path,
            app_name,
            custom_title,
            source_anchor,
            search_text,
            content_length,
            tag_id,
            blob_path,
            is_temporary,
            is_encrypted,
            received_from_lan,
            clipboard_representations
        ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(unique_id) WHERE unique_id <> '' DO UPDATE SET
            id = CASE WHEN ? THEN excluded.id ELSE ClipboardHistory.id END,
            type = excluded.type,
            item_type = excluded.item_type,
            data = excluded.data,
            preview_data = excluded.preview_data,
            timestamp = excluded.timestamp,
            app_path = excluded.app_path,
            app_name = excluded.app_name,
            custom_title = COALESCE(excluded.custom_title, ClipboardHistory.custom_title),
            source_anchor = excluded.source_anchor,
            search_text = excluded.search_text,
            content_length = excluded.content_length,
            tag_id = \(tag),
            blob_path = excluded.blob_path,
            is_temporary = excluded.is_temporary AND \(tag) <> \(DeckTag.importantTagId),
            is_encrypted = excluded.is_encrypted,
            received_from_lan = MAX(ClipboardHistory.received_from_lan, excluded.received_from_lan),
            clipboard_representations = excluded.clipboard_representations
        RETURNING id, tag_id, custom_title, received_from_lan, is_temporary
        """
    }

    private nonisolated func cachedUpsertStatement(using db: Connection) throws -> OpaquePointer {
        if let stmt = upsertClipboardHistoryStatement {
            return stmt
        }

        var statement: OpaquePointer?
        let rc = sqlite3_prepare_v3(
            db.handle,
            cachedUpsertClipboardHistorySQL,
            -1,
            UInt32(SQLITE_PREPARE_PERSISTENT),
            &statement,
            nil
        )
        guard rc == SQLITE_OK, let statement else {
            throw sqliteError(db, operation: "prepare cached clipboard upsert")
        }
        upsertClipboardHistoryStatement = statement
        return statement
    }

    private nonisolated func bindText(_ value: String?, to index: Int32, statement: OpaquePointer, db: Connection) throws {
        guard let value else {
            try checkSQLite(sqlite3_bind_null(statement, index), db: db, operation: "bind null text \(index)")
            return
        }
        let rc: Int32
        if let contiguousRC = value.utf8.withContiguousStorageIfAvailable({ buf -> Int32 in
            guard let base = buf.baseAddress else {
                return sqlite3_bind_text(statement, index, "", 0, Self.sqliteTransient)
            }
            // Match C-string NUL-truncation semantics (`importBlobCleanupID`) without allocating a copy.
            let len: Int
            if let nul = memchr(base, 0, buf.count) {
                len = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(nul))
            } else {
                len = buf.count
            }
            return sqlite3_bind_text(
                statement,
                index,
                UnsafeRawPointer(base).assumingMemoryBound(to: CChar.self),
                Int32(len),
                Self.sqliteTransient
            )
        }) {
            rc = contiguousRC
        } else {
            rc = value.withCString { cString in
                sqlite3_bind_text(statement, index, cString, -1, Self.sqliteTransient)
            }
        }
        try checkSQLite(rc, db: db, operation: "bind text \(index)")
    }

    private nonisolated func bindBlob(_ value: Data?, to index: Int32, statement: OpaquePointer, db: Connection) throws {
        guard let value else {
            try checkSQLite(sqlite3_bind_null(statement, index), db: db, operation: "bind null blob \(index)")
            return
        }
        if value.isEmpty {
            try checkSQLite(sqlite3_bind_zeroblob(statement, index, 0), db: db, operation: "bind empty blob \(index)")
            return
        }
        let rc = value.withUnsafeBytes { rawBuffer in
            sqlite3_bind_blob(statement, index, rawBuffer.baseAddress, Int32(value.count), Self.sqliteTransient)
        }
        try checkSQLite(rc, db: db, operation: "bind blob \(index)")
    }

    private nonisolated func bindInt64(_ value: Int64, to index: Int32, statement: OpaquePointer, db: Connection) throws {
        try checkSQLite(sqlite3_bind_int64(statement, index, value), db: db, operation: "bind int64 \(index)")
    }

    private nonisolated func bindInt(_ value: Int, to index: Int32, statement: OpaquePointer, db: Connection) throws {
        try checkSQLite(sqlite3_bind_int64(statement, index, Int64(value)), db: db, operation: "bind int \(index)")
    }

    private nonisolated func bindBool(_ value: Bool, to index: Int32, statement: OpaquePointer, db: Connection) throws {
        try bindInt(value ? 1 : 0, to: index, statement: statement, db: db)
    }

    nonisolated func insertPreparedPayload(
        _ payload: InsertPayload,
        order: RowOrder = .keepPosition,
        using db: Connection
    ) throws -> InsertedRow {
        let statement = try cachedUpsertStatement(using: db)
        var finalizeAfterReset = false
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            if finalizeAfterReset {
                finalizeCachedStatements()
            }
        }

        try bindText(payload.uniqueId, to: 1, statement: statement, db: db)
        try bindText(payload.pasteboardType, to: 2, statement: statement, db: db)
        try bindText(payload.itemType, to: 3, statement: statement, db: db)
        try bindBlob(payload.data, to: 4, statement: statement, db: db)
        try bindBlob(payload.previewData, to: 5, statement: statement, db: db)
        try bindInt64(payload.timestamp, to: 6, statement: statement, db: db)
        try bindText(payload.appPath, to: 7, statement: statement, db: db)
        try bindText(payload.appName, to: 8, statement: statement, db: db)
        try bindText(payload.customTitle, to: 9, statement: statement, db: db)
        try bindText(payload.sourceAnchor, to: 10, statement: statement, db: db)
        try bindText(payload.searchText, to: 11, statement: statement, db: db)
        try bindInt(payload.contentLength, to: 12, statement: statement, db: db)
        try bindInt(payload.tagId, to: 13, statement: statement, db: db)
        try bindText(payload.blobPath, to: 14, statement: statement, db: db)
        try bindBool(payload.isTemporary && payload.tagId != DeckTag.importantTagId, to: 15, statement: statement, db: db)
        try bindBool(payload.isEncrypted, to: 16, statement: statement, db: db)
        try bindBool(payload.receivedFromLAN, to: 17, statement: statement, db: db)
        try bindBlob(payload.representationData, to: 18, statement: statement, db: db)
        try bindBool(order == .insertionOrder, to: 19, statement: statement, db: db)

        let rc = sqlite3_step(statement)
        if rc == SQLITE_ROW {
            let id = sqlite3_column_int64(statement, 0)
            guard id > 0 else { throw ImportError.insertFailed(payload.uniqueId) }
            let row = InsertedRow(
                rowId: id,
                tagId: Int(sqlite3_column_int64(statement, 1)),
                isTemporary: sqlite3_column_int(statement, 4) != 0,
                customTitle: sqlite3_column_text(statement, 2).map { String(cString: $0) },
                receivedFromLAN: sqlite3_column_int(statement, 3) != 0
            )
            // RETURNING precedes the implicit commit, which can still fail.
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw sqliteError(db, operation: "finish clipboard upsert")
            }
            return row
        }
        if rc == SQLITE_SCHEMA {
            // Reprepare on next insert, but only after the active statement has
            // passed through the normal reset/clear cleanup above.
            finalizeAfterReset = true
        }
        throw sqliteError(db, operation: "execute cached clipboard upsert")
    }

    func insert(
        item: ClipboardItem,
        scheduleSemanticEmbedding: Bool = true,
        expectedStorageGeneration: UInt64? = nil
    ) async -> Int64 {
        let write = Diagnostics.begin(.historyWrite)
        guard !encryptionMigrationInProgress else { return -1 }
        if let expectedStorageGeneration, currentStorageGeneration != expectedStorageGeneration { return -1 }
        // Before the lease, which others wait for: macOS may be asking the person.
        guard let cipher = await SecurityService.prepareKey() else {
            write?.finish(.keyUnavailable)
            return -1
        }
        let requiresLease = needsBlobLease(for: item)
        let lease = requiresLease ? await BlobStorage.acquireStagingLease() : nil
        guard !encryptionMigrationInProgress else { return -1 }
        defer { withExtendedLifetime(lease) {} }
        guard item.blobPath == nil || lease != nil,
              let payload = await prepareInsertPayload(for: item, lease: lease, cipher: cipher) else {
            write?.finish(.prepareFailed)
            return -1
        }

        let result = await withDBAsync { () throws -> InsertedRow? in
            guard !self.encryptionMigrationInProgress, cipher.isCurrent else { return nil }
            guard let db = self.db, self.table != nil else {
                write?.finish(.databaseFailed)
                return nil
            }
            guard Self.database(db, matches: lease) else { return nil }
            if let expectedStorageGeneration, self.currentStorageGeneration != expectedStorageGeneration { return nil }
            return try self.insertPreparedPayload(payload, using: db)
        } ?? nil

        guard let result else {
            write?.finish(.databaseFailed)
            return -1
        }
        if let expectedStorageGeneration, currentStorageGeneration != expectedStorageGeneration { return -1 }

        // Invalidate only this id in the search cache (cheaper than nuking everything).
        invalidateSearchCache(ids: [result.rowId])

        await log.debug("Inserted item with id: \(result.rowId)")
        if let expectedStorageGeneration, currentStorageGeneration != expectedStorageGeneration { return -1 }
        item.tagId = result.tagId
        item.isTemporary = result.isTemporary
        item.customTitle = result.customTitle.flatMap { HistoryCipher.open($0, isSealed: payload.isEncrypted, with: cipher.key) }
        item.receivedFromLAN = result.receivedFromLAN
        item.storageBinding = currentItemStorageBinding()
        if scheduleSemanticEmbedding,
           shouldScheduleSemanticEmbedding(for: payload, stored: result) {
            scheduleSemanticEmbeddingUpdate(id: result.rowId, searchText: payload.searchTextPlain)
        }
        write?.finish()
        return result.rowId
    }

    func insertBatch(_ items: [ClipboardItem]) async -> [Int64] {
        guard !items.isEmpty, !encryptionMigrationInProgress, let cipher = await SecurityService.prepareKey() else { return [] }
        let requiresLease = items.contains { needsBlobLease(for: $0) }
        let lease = requiresLease ? await BlobStorage.acquireStagingLease() : nil
        guard !encryptionMigrationInProgress else { return [] }
        defer { withExtendedLifetime(lease) {} }

        var payloads: [InsertPayload] = []
        payloads.reserveCapacity(items.count)
        for item in items where item.blobPath == nil || lease != nil {
            if let payload = await prepareInsertPayload(for: item, lease: lease, cipher: cipher) {
                payloads.append(payload)
            }
        }

        guard !payloads.isEmpty else { return [] }

        let results: [InsertedRow]? = await withDBAsync { @Sendable [payloads] in
            guard !self.encryptionMigrationInProgress, cipher.isCurrent,
                  let db = self.db, self.table != nil,
                  Self.database(db, matches: lease) else { return [] }
            var rows: [InsertedRow] = []
            try db.transaction {
                rows = try payloads.map { try self.insertPreparedPayload($0, using: db) }
            }
            return rows
        }

        guard let results else { return [] }
        let rowIds = results.map(\.rowId)
        invalidateSearchCache(ids: rowIds)
        for (payload, row) in zip(payloads, results) where shouldScheduleSemanticEmbedding(for: payload, stored: row) {
            scheduleSemanticEmbeddingUpdate(id: row.rowId, searchText: payload.searchTextPlain)
        }
        return rowIds
    }
}
