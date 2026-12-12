// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
@preconcurrency import SQLite
import SQLite3

extension DeckSQLManager {
    /// Preserve existing user tag when the new payload is untagged (`-1`).
    /// This prevents duplicate-copy upserts from silently clearing manual tags.
    private nonisolated static func mergedTagId(incoming: Int, existing: Int?) -> Int {
        guard incoming == -1, let existing, existing != -1 else { return incoming }
        return existing
    }

    /// Preserve LAN-received marker when a duplicate `unique_id` upsert supplies `false` (e.g. local re-copy).
    private nonisolated static func mergedReceivedFromLAN(incoming: Bool, existing: Bool?) -> Bool {
        incoming || (existing ?? false)
    }

    struct InsertPayload: Sendable {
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
        isSecurityMode: Bool
    ) -> InsertPayload? {
        let representationData = item.resolvedRepresentationData()
        guard !item.hasRepresentationData || representationData != nil else { return nil }
        let storedRepresentations = isSecurityMode ? representationData.flatMap(encryptData) : representationData
        guard representationData == nil || storedRepresentations != nil else { return nil }
        let encodedSourceAnchor = item.sourceAnchor?.toJSON()
        let normalizedCustomTitle = ClipboardItem.normalizedCustomTitle(item.customTitle)
        let encryptedData: Data
        let encryptedPreviewData: Data?
        let encryptedSearchText: String
        let encryptedAppName: String
        let encryptedCustomTitle: String?
        let encryptedSourceAnchor: String?

        if isSecurityMode {
            guard let data = encryptData(dataToStore),
                  let searchText = encryptString(item.searchText),
                  let appName = encryptString(item.appName) else {
                return nil
            }
            if let previewData = previewData {
                guard let encryptedPreview = encryptData(previewData) else { return nil }
                encryptedPreviewData = encryptedPreview
            } else {
                encryptedPreviewData = nil
            }
            encryptedData = data
            encryptedSearchText = searchText
            encryptedAppName = appName
            if let normalizedCustomTitle {
                guard let encryptedTitle = encryptString(normalizedCustomTitle) else { return nil }
                encryptedCustomTitle = encryptedTitle
            } else {
                encryptedCustomTitle = nil
            }
            if let encodedSourceAnchor {
                guard let encryptedAnchor = encryptString(encodedSourceAnchor) else { return nil }
                encryptedSourceAnchor = encryptedAnchor
            } else {
                encryptedSourceAnchor = nil
            }
        } else {
            encryptedData = dataToStore
            encryptedPreviewData = previewData
            encryptedSearchText = item.searchText
            encryptedAppName = item.appName
            encryptedCustomTitle = normalizedCustomTitle
            encryptedSourceAnchor = encodedSourceAnchor
        }

        return InsertPayload(
            uniqueId: item.uniqueId,
            pasteboardType: item.pasteboardType.rawValue,
            itemType: item.itemType.rawValue,
            data: encryptedData,
            previewData: encryptedPreviewData,
            representationData: storedRepresentations,
            timestamp: item.timestamp,
            appPath: item.appPath,
            appName: encryptedAppName,
            customTitle: encryptedCustomTitle,
            sourceAnchor: encryptedSourceAnchor,
            searchText: encryptedSearchText,
            contentLength: item.contentLength,
            tagId: item.tagId,
            blobPath: blobPath,
            isTemporary: item.isTemporary,
            isEncrypted: isSecurityMode,
            receivedFromLAN: item.receivedFromLAN,
            searchTextPlain: item.searchText
        )
    }

    private func shouldScheduleSemanticEmbedding(for payload: InsertPayload) -> Bool {
        if payload.receivedFromLAN,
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

    func prepareInsertPayload(for item: ClipboardItem, lease: BlobStorage.LifecycleLease?) async -> InsertPayload? {
        let payloadData = item.data
        var dataToStore = payloadData
        var blobPath = item.blobPath
        var previewData = item.resolvedPreviewData()
        let isSecurityMode = DeckUserDefaults.securityModeEnabled

        if item.itemType == .image && payloadData.count > Const.largeBlobThreshold {
            // Large image blobs can be 10s-100s of MB. Persisting them synchronously on the
            // caller's executor (often MainActor via UI-driven insert) causes visible UI stalls.
            // Offload to BlobStorage's IO queue while preserving the exact insert semantics.
            if let lease, let path = await BlobStorage.shared.storeAsync(
                data: payloadData,
                uniqueId: item.uniqueId,
                encrypt: isSecurityMode,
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
                uniqueId: item.uniqueId,
                encrypt: isSecurityMode,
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
            isSecurityMode: isSecurityMode
        )
    }

    private func prepareImportPayload(
        for item: ClipboardItem, lease: BlobStorage.LifecycleLease?, reservations: BlobStorage.ImportNameReservations?,
        isSecurityMode: Bool, createdBlobPaths: inout [String]
    ) async -> InsertPayload? {
        let data = item.data
        var dataToStore = data
        var blobPath = item.blobPath
        var previewData = item.resolvedPreviewData()
        let isImage = item.itemType == .image

        if (isImage || item.isUnsupported) && data.count > Const.largeBlobThreshold {
            if let lease, let reservations, let blob = await BlobStorage.shared.storeForImport(
                data: data,
                uniqueId: item.uniqueId,
                encrypt: isSecurityMode,
                lease: lease,
                reservations: reservations
            ) {
                if blob.created { createdBlobPaths.append(blob.path) }
                blobPath = blob.path
                dataToStore = Data()
                if isImage, previewData?.isEmpty ?? true {
                    previewData = await ClipboardItem.generatePreviewThumbnailDataAsync(from: data, maxSize: 200)
                    await log.debug("Pre-generated thumbnail for large image (\(data.count) bytes) during import")
                }
            }
        } else if isImage, data.count > 50 * 1024, previewData?.isEmpty ?? true {
            previewData = await ClipboardItem.generatePreviewThumbnailDataAsync(from: data, maxSize: 200)
            await log.debug("Pre-generated thumbnail for medium image (\(data.count) bytes) during import")
        }

        return makeInsertPayload(
            for: item,
            dataToStore: dataToStore,
            previewData: previewData,
            blobPath: blobPath,
            isSecurityMode: isSecurityMode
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
        """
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
            type = excluded.type,
            item_type = excluded.item_type,
            data = excluded.data,
            preview_data = excluded.preview_data,
            timestamp = excluded.timestamp,
            app_path = excluded.app_path,
            app_name = excluded.app_name,
            custom_title = excluded.custom_title,
            source_anchor = excluded.source_anchor,
            search_text = excluded.search_text,
            content_length = excluded.content_length,
            tag_id = CASE
                WHEN excluded.tag_id = -1 AND ClipboardHistory.tag_id != -1
                THEN ClipboardHistory.tag_id
                ELSE excluded.tag_id
            END,
            blob_path = excluded.blob_path,
            is_temporary = excluded.is_temporary,
            is_encrypted = excluded.is_encrypted,
            received_from_lan = MAX(ClipboardHistory.received_from_lan, excluded.received_from_lan),
            clipboard_representations = excluded.clipboard_representations
        RETURNING id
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

    private nonisolated func runCachedUpsert(
        _ payload: InsertPayload,
        using db: Connection
    ) throws -> Int64 {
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
        try bindBool(payload.isTemporary, to: 15, statement: statement, db: db)
        try bindBool(payload.isEncrypted, to: 16, statement: statement, db: db)
        try bindBool(payload.receivedFromLAN, to: 17, statement: statement, db: db)
        try bindBlob(payload.representationData, to: 18, statement: statement, db: db)

        let rc = sqlite3_step(statement)
        if rc == SQLITE_ROW {
            return sqlite3_column_int64(statement, 0)
        }
        if rc == SQLITE_SCHEMA {
            // Reprepare on next insert, but only after the active statement has
            // passed through the normal reset/clear cleanup above.
            finalizeAfterReset = true
        }
        throw sqliteError(db, operation: "execute cached clipboard upsert")
    }

    nonisolated func insertPreparedPayload(
        _ payload: InsertPayload,
        using db: Connection,
        table: Table
    ) throws -> (rowId: Int64, usedUpsert: Bool) {
        // Prefer UPSERT to avoid delete+insert write amplification on hot-path inserts.
        if supportsUniqueIdUpsert {
            do {
                let rowId = try runCachedUpsert(payload, using: db)
                return (rowId, true)
            } catch {
                // Likely reasons:
                // - SQLite < 3.24 (no UPSERT) / < 3.35 (no RETURNING)
                // - Unique constraint not present / not matched
                finalizeCachedStatements()
                supportsUniqueIdUpsert = false
                log.debug("UPSERT(unique_id) unavailable, fallback to delete+insert: \(error.localizedDescription)")
            }
        }

        let deleteQuery = table.filter(Col.uniqueId == payload.uniqueId)
        let existingRow = try db.pluck(deleteQuery.select(Col.tagId, Col.receivedFromLan))
        let existingTagId: Int?
        let existingReceivedFromLAN: Bool?
        if let row = existingRow {
            existingTagId = try row.get(Col.tagId)
            existingReceivedFromLAN = try row.get(Col.receivedFromLan)
        } else {
            existingTagId = nil
            existingReceivedFromLAN = nil
        }
        let mergedTagId = Self.mergedTagId(incoming: payload.tagId, existing: existingTagId)
        let mergedReceivedFromLAN = Self.mergedReceivedFromLAN(incoming: payload.receivedFromLAN, existing: existingReceivedFromLAN)
        _ = try db.run(deleteQuery.delete())

        let insert = table.insert(
            Col.uniqueId <- payload.uniqueId,
            Col.type <- payload.pasteboardType,
            Col.itemType <- payload.itemType,
            Col.data <- payload.data,
            Col.previewData <- payload.previewData,
            Col.ts <- payload.timestamp,
            Col.appPath <- payload.appPath,
            Col.appName <- payload.appName,
            Col.customTitle <- payload.customTitle,
            Col.sourceAnchor <- payload.sourceAnchor,
            Col.searchText <- payload.searchText,
            Col.length <- payload.contentLength,
            Col.tagId <- mergedTagId,
            Col.blobPath <- payload.blobPath,
            Col.isTemporary <- payload.isTemporary,
            Col.isEncrypted <- payload.isEncrypted,
            Col.receivedFromLan <- mergedReceivedFromLAN,
            Col.clipboardRepresentations <- payload.representationData
        )

        return (try db.run(insert), false)
    }

    func importItemsAtomically(_ items: [ClipboardItem]) async throws -> Int {
        guard !items.isEmpty else { return 0 }
        guard !encryptionMigrationInProgress else { throw ImportError.databaseUnavailable }
        var createdBlobPaths: [String] = []
        var storageDirectory: URL?
        var attemptedInsert = false
        let payloads: [InsertPayload]
        let rowIds: [Int64]
        let previousBlobPaths: [String]

        do {
            let requiresLease = items.contains { needsBlobLease(for: $0) }
            let lease = requiresLease ? await BlobStorage.acquireImportLease() : nil
            if requiresLease, lease == nil, items.contains(where: { $0.blobPath != nil }) {
                throw ImportError.databaseUnavailable
            }
            storageDirectory = lease?.storageDirectory
            defer { withExtendedLifetime(lease) {} }

            let isSecurityMode = DeckUserDefaults.securityModeEnabled
            let reservations: BlobStorage.ImportNameReservations?
            if let lease {
                let filenames = Set(items.lazy.filter {
                    ($0.itemType == .image || $0.isUnsupported) && $0.data.count > Const.largeBlobThreshold
                }.compactMap {
                    BlobStorage.shared.importBlobFilename(uniqueId: $0.uniqueId, encrypt: isSecurityMode)
                })
                reservations = await BlobStorage.importNameReservations(for: filenames, in: lease.storageDirectory)
            } else {
                reservations = nil
            }

            var prepared: [InsertPayload] = []
            prepared.reserveCapacity(items.count)
            for item in items {
                guard let payload = await prepareImportPayload(
                    for: item, lease: lease, reservations: reservations, isSecurityMode: isSecurityMode,
                    createdBlobPaths: &createdBlobPaths
                ) else {
                    throw ImportError.payloadPreparationFailed(item.uniqueId)
                }
                prepared.append(payload)
            }
            payloads = prepared

            attemptedInsert = true
            (rowIds, previousBlobPaths) = try await asyncOnDBQueue {
                guard !self.encryptionMigrationInProgress,
                      let db = self.db, let table = self.table,
                      Self.database(db, matches: lease) else {
                    throw ImportError.databaseUnavailable
                }

                return try self.insertPreparedPayloadsInTransaction(
                    payloads, using: db, table: table, captureBlobPaths: lease != nil
                )
            }
        } catch {
            // The import's lease is out of scope before attempting cleanup.
            if let storageDirectory, !createdBlobPaths.isEmpty {
                _ = await BlobStorage.shared.removeUnreferenced(paths: createdBlobPaths, in: storageDirectory)
            }
            if attemptedInsert { handleDBError(error) }
            throw error
        }

        invalidateSearchCache()
        if let storageDirectory, !previousBlobPaths.isEmpty || !createdBlobPaths.isEmpty {
            var seenIDs: Set<Data> = []
            let retainedPaths = Set(payloads.reversed().compactMap { payload -> Data? in
                // Let the live reference check resolve empty IDs: UPSERT appends them,
                // while legacy delete+insert replaces them.
                let id = Self.importBlobCleanupID(payload.uniqueId)
                guard !id.isEmpty, seenIDs.insert(Data(id.utf8)).inserted else { return nil }
                return payload.blobPath.map { Data($0.utf8) }
            })
            let obsoletePaths = (previousBlobPaths + createdBlobPaths).filter { !retainedPaths.contains(Data($0.utf8)) }
            // The import lease has ended. Recheck current DB references and aliases before deleting.
            _ = await BlobStorage.shared.removeUnreferenced(paths: obsoletePaths, in: storageDirectory)
        }

        for (index, rowId) in rowIds.enumerated() where rowId > 0 {
            await log.debug("Imported item with id: \(rowId)")
            if shouldScheduleSemanticEmbedding(for: payloads[index]) {
                scheduleSemanticEmbeddingUpdate(id: rowId, searchText: payloads[index].searchTextPlain)
            }
        }
        return rowIds.count
    }

    private nonisolated static func importBlobCleanupID(_ id: String) -> String {
        // Both SQLite binders use nul-terminated text, including the legacy insert path.
        guard let end = id.utf8.firstIndex(of: 0) else { return id }
        return String(decoding: id.utf8[..<end], as: UTF8.self)
    }

    private nonisolated func insertPreparedPayloadsInTransaction(
        _ payloads: [InsertPayload],
        using db: Connection,
        table: Table,
        captureBlobPaths: Bool = false
    ) throws -> (rowIds: [Int64], previousBlobPaths: [String]) {
        var rowIds: [Int64] = []
        rowIds.reserveCapacity(payloads.count)
        var previousBlobPaths: [String] = []

        try db.transaction(captureBlobPaths ? .immediate : .deferred) {
            if captureBlobPaths {
                let attached = table.select(Col.blobPath).filter(Col.blobPath != nil)
                let ids = payloads.map { Self.importBlobCleanupID($0.uniqueId) }
                for chunk in ids.filter({ !$0.isEmpty }).chunked(into: 500) {
                    // Match the partial unique index's predicate to keep these lookups indexed.
                    let query = attached.filter(Col.uniqueId != "" && chunk.contains(Col.uniqueId))
                    previousBlobPaths.append(contentsOf: try db.prepareRowIterator(query).compactMap {
                        try $0.get(Col.blobPath)
                    })
                }
                if ids.contains("") {
                    let query = attached.filter(Col.uniqueId == "")
                    previousBlobPaths.append(contentsOf: try db.prepareRowIterator(query).compactMap {
                        try $0.get(Col.blobPath)
                    })
                }
            }

            for payload in payloads {
                let result = try insertPreparedPayload(payload, using: db, table: table)
                guard result.rowId > 0 else {
                    throw ImportError.insertFailed(payload.uniqueId)
                }
                rowIds.append(result.rowId)
            }
        }

        return (rowIds, previousBlobPaths)
    }

    func insert(
        item: ClipboardItem,
        scheduleSemanticEmbedding: Bool = true,
        expectedStorageGeneration: UInt64? = nil
    ) async -> Int64 {
        guard !encryptionMigrationInProgress else { return -1 }
        if let expectedStorageGeneration, currentStorageGeneration != expectedStorageGeneration { return -1 }
        let requiresLease = needsBlobLease(for: item)
        let lease = requiresLease ? await BlobStorage.acquireStagingLease() : nil
        guard !encryptionMigrationInProgress else { return -1 }
        guard item.blobPath == nil || lease != nil else { return -1 }
        defer { withExtendedLifetime(lease) {} }
        guard let payload = await prepareInsertPayload(for: item, lease: lease) else { return -1 }

        let result: (rowId: Int64, usedUpsert: Bool)? = await withDBAsync {
            guard !self.encryptionMigrationInProgress,
                  let db = self.db, let table = self.table,
                  Self.database(db, matches: lease) else { return (-1, false) }
            if let expectedStorageGeneration, self.currentStorageGeneration != expectedStorageGeneration { return (-1, false) }
            return try self.insertPreparedPayload(payload, using: db, table: table)
        }

        guard let result, result.rowId > 0 else { return -1 }
        if let expectedStorageGeneration, currentStorageGeneration != expectedStorageGeneration { return -1 }

        // Invalidate only this id in the search cache (cheaper than nuking everything).
        invalidateSearchCache(ids: [result.rowId])

        await log.debug("Inserted item with id: \(result.rowId)")
        if let expectedStorageGeneration, currentStorageGeneration != expectedStorageGeneration { return -1 }
        if scheduleSemanticEmbedding,
           shouldScheduleSemanticEmbedding(for: payload) {
            scheduleSemanticEmbeddingUpdate(id: result.rowId, searchText: payload.searchTextPlain)
        }
        return result.rowId
    }

    func insertBatch(_ items: [ClipboardItem]) async -> [Int64] {
        guard !items.isEmpty, !encryptionMigrationInProgress else { return [] }
        let requiresLease = items.contains { needsBlobLease(for: $0) }
        let lease = requiresLease ? await BlobStorage.acquireStagingLease() : nil
        guard !encryptionMigrationInProgress else { return [] }
        defer { withExtendedLifetime(lease) {} }

        var payloads: [InsertPayload] = []
        payloads.reserveCapacity(items.count)
        for item in items where item.blobPath == nil || lease != nil {
            if let payload = await prepareInsertPayload(for: item, lease: lease) {
                payloads.append(payload)
            }
        }

        guard !payloads.isEmpty else { return [] }

        let rowIds: [Int64]? = await withDBAsync {
            guard !self.encryptionMigrationInProgress,
                  let db = self.db, let table = self.table,
                  Self.database(db, matches: lease) else { return [] }
            return try self.insertPreparedPayloadsInTransaction(payloads, using: db, table: table).rowIds
        }

        guard let rowIds else { return [] }
        invalidateSearchCache(ids: rowIds.filter { $0 > 0 })

        for (index, rowId) in rowIds.enumerated() where rowId > 0 {
            await log.debug("Inserted item with id: \(rowId)")
            if shouldScheduleSemanticEmbedding(for: payloads[index]) {
                scheduleSemanticEmbeddingUpdate(id: rowId, searchText: payloads[index].searchTextPlain)
            }
        }

        return rowIds.filter { $0 > 0 }
    }
}
