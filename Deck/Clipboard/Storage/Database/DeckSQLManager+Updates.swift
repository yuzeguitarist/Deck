// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
@preconcurrency import SQLite
import SQLite3

extension DeckSQLManager {
    /// - Parameter isUpkeep: Nobody asked for it, so the clip stays on the person's other devices.
    func delete(
        filter: SQLite.Expression<Bool>,
        isUpkeep: Bool = false,
        canBeginDeletion: (@Sendable () -> Bool)? = nil
    ) async -> DeletionResult? {
        let result = await delete(filter: filter, id: nil, isUpkeep: isUpkeep, canBeginDeletion: canBeginDeletion)
        if let result {
            await log.debug("Deleted \(result.count) items")
        }
        return result
    }

    private func delete(
        filter: SQLite.Expression<Bool>,
        id: Int64?,
        isUpkeep: Bool,
        canBeginDeletion: (@Sendable () -> Bool)?
    ) async -> DeletionResult? {
        let result = await withDBAsync { () throws -> DeletionResult? in
            guard canBeginDeletion?() != false, let db = self.db, let table = self.table else { return nil }
            do {
                return try Self.deleteRows(
                    table.filter(filter),
                    using: db,
                    isUpkeep: isUpkeep,
                    canBeginDeletion: canBeginDeletion
                )
            } catch is CancellationError {
                return nil
            }
        } ?? nil
        if let result, result.count > 0 {
            invalidateSearchCache(ids: id.map { [$0] })
        }
        return result
    }

    static nonisolated func deleteRows(
        _ query: Table,
        using db: Connection,
        isUpkeep: Bool,
        canBeginDeletion: (@Sendable () -> Bool)? = nil
    ) throws -> DeletionResult {
        let paths = query.select(Col.blobPath).filter(Col.blobPath != nil)
            .order(Col.ts.desc, Col.id.desc)
        var count = 0
        var blobPaths: [String] = []
        var storageDirectory: URL?
        var files: [String] = []

        // Keep the selected paths and the deletion on the same writer transaction.
        try db.transaction(.immediate) {
            blobPaths = try db.prepareRowIterator(paths).compactMap { try $0.get(Col.blobPath) }
            if !blobPaths.isEmpty {
                storageDirectory = databaseStorageDirectory(db)
            }
            files = try fileClipIDs(query, using: db)
            // Acquiring the writer transaction or reading the selected paths may have outlasted the request.
            guard canBeginDeletion?() != false else { throw CancellationError() }
            count = isUpkeep
                ? try keepingToThisMac(db) { try db.run(query.delete()) }
                : try db.run(query.delete())
        }
        removeReceivedFiles(of: files, using: db)
        return DeletionResult(count: count, blobPaths: blobPaths, storageDirectory: storageDirectory)
    }

    static nonisolated func databaseStorageDirectory(_ db: Connection) -> URL? {
        guard let filename = sqlite3_db_filename(db.handle, "main") else { return nil }
        let path = String(cString: filename)
        guard !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).deletingLastPathComponent()
    }

    @discardableResult
    func deleteAll() -> URL? {
        let preferTrigram = syncOnDBQueue { ftsUsesTrigram }
        dropFTS5TableAndTriggers(reason: "delete all")
        dropVecTables()

        let storageDirectory = withDB { () throws -> URL? in
            guard let db = self.db, let table = self.table,
                  let directory = Self.databaseStorageDirectory(db) else { return nil }
            var files: [String] = []
            try db.transaction(.immediate) {
                files = try Self.fileClipIDs(table, using: db)
                try Self.recordClearing(db) { try db.run(table.delete()) }
            }
            Self.removeReceivedFiles(of: files, using: db)
            dbPathLock.withLock { storageGeneration &+= 1 }
            return directory
        } ?? nil
        if storageDirectory != nil {
            _ = withDB {
                guard let db = self.db else { return false }
                try db.run("DELETE FROM ClipboardHistory_embedding")
                return true
            }
            createFTS5Table(forceRecreate: true, preferTrigram: preferTrigram)
            log.info("Deleted all items from database")
        } else {
            rebuildFTSIndex(preferTrigram: preferTrigram)
            log.warn("Delete all items did not complete; FTS index was rebuilt from remaining rows")
        }
        invalidateSearchCache()
        if storageDirectory != nil {
            scheduleDatabaseVacuum(reason: "delete all")
        }
        return storageDirectory
    }

    func delete(
        id: Int64,
        isUpkeep: Bool = false,
        canBeginDeletion: (@Sendable () -> Bool)? = nil
    ) async -> DeletionResult? {
        let result = await delete(filter: Col.id == id, id: id, isUpkeep: isUpkeep, canBeginDeletion: canBeginDeletion)
        if let result, result.count > 0 {
            await log.debug("Deleted item with id \(id): \(result.count) rows")
        }
        return result
    }

    nonisolated func recordPasteTimestamp(id: Int64, uniqueId: String, timestamp: Int64) {
        let generation = currentStorageGeneration
        // Submit timestamps in the same order as the paste calls.
        dbQueue.async { [weak self] in
            guard let self, self.currentStorageGeneration == generation else { return }
            self.withDB {
                guard let db = self.db, let table = self.table else { return }
                var identity = Col.uniqueId == uniqueId
                if self.pendingUniqueIdBackfill[id] == uniqueId {
                    identity = identity || Col.uniqueId == ""
                }
                let query = table.filter(Col.id == id && identity && Col.ts != timestamp)
                _ = try db.run(query.update(Col.ts <- timestamp))
            }
        }
    }

    func update(id: Int64, item: ClipboardItem) async {
        guard !encryptionMigrationInProgress else { return }
        // A long text whose full version could not be read back holds only its head;
        // writing it would truncate the stored text.
        guard item.isSearchTextComplete else {
            await log.error("Skipped updating item \(id): its full text is not loaded")
            return
        }
        let requiresLease = needsBlobLease(for: item, hasFullData: item.hasFullData)
        let lease = requiresLease ? await BlobStorage.acquireStagingLease() : nil
        guard !encryptionMigrationInProgress else { return }
        guard item.blobPath == nil || lease != nil else { return }
        defer { withExtendedLifetime(lease) {} }
        // Keep update behavior aligned with insert, including blob storage handling.
        let payloadData = item.data
        var dataToStore = payloadData
        var previewData = item.resolvedPreviewData()
        var blobPathToStore = item.blobPath
        let isSecurityMode = DeckUserDefaults.securityModeEnabled
        let representationData = item.resolvedRepresentationData()
        guard !item.hasRepresentationData || representationData != nil else { return }
        let storedRepresentations = isSecurityMode ? representationData.flatMap(encryptData) : representationData
        guard representationData == nil || storedRepresentations != nil else { return }

        if item.itemType == .image, item.hasFullData, payloadData.count > Const.largeBlobThreshold {
            // Large updates can also be triggered from UI flows (e.g., edits / reprocessing).
            // Persist off the caller's executor to keep UI responsive.
            if let lease, let path = await BlobStorage.shared.storeAsync(
                data: payloadData,
                uniqueId: item.uniqueId,
                encrypt: isSecurityMode,
                lease: lease
            ) {
                blobPathToStore = path

                if previewData?.isEmpty ?? true {
                    previewData = await ClipboardItem.generatePreviewThumbnailDataAsync(from: payloadData, maxSize: 200)
                    await log.debug("Pre-generated thumbnail for large image (\(payloadData.count) bytes) during update")
                }

                dataToStore = Data()
            }
        } else if item.isUnsupported, item.hasFullData, payloadData.count > Const.largeBlobThreshold {
            if let lease, let path = await BlobStorage.shared.storeAsync(
                data: payloadData,
                uniqueId: item.uniqueId,
                encrypt: isSecurityMode,
                lease: lease
            ) {
                blobPathToStore = path
                dataToStore = Data()
            }
        } else if item.itemType == .image, payloadData.count > 50 * 1024, (previewData?.isEmpty ?? true) {
            previewData = await ClipboardItem.generatePreviewThumbnailDataAsync(from: payloadData, maxSize: 200)
            await log.debug("Pre-generated thumbnail for medium image (\(payloadData.count) bytes) during update")
        }

        if blobPathToStore != nil {
            if let preview = previewData, !preview.isEmpty {
                dataToStore = Data()
            } else {
                dataToStore = previewData ?? dataToStore
            }
        } else if !item.hasFullData, let fullData = item.loadFullData() {
            dataToStore = fullData
        }

        let encryptedData: Data
        let encryptedPreviewData: Data?
        let encryptedSearchText: String
        let encryptedAppName: String
        let encryptedCustomTitle: String?
        let encryptedSourceAnchor: String?
        let encodedSourceAnchor = item.sourceAnchor?.toJSON()
        let normalizedCustomTitle = ClipboardItem.normalizedCustomTitle(item.customTitle)

        if isSecurityMode {
            guard let data = encryptData(dataToStore),
                  let searchText = encryptString(item.searchText),
                  let appName = encryptString(item.appName) else {
                return
            }
            if let previewData {
                guard let encryptedPreview = encryptData(previewData) else { return }
                encryptedPreviewData = encryptedPreview
            } else {
                encryptedPreviewData = nil
            }
            encryptedData = data
            encryptedSearchText = searchText
            encryptedAppName = appName
            if let normalizedCustomTitle {
                guard let encryptedTitle = encryptString(normalizedCustomTitle) else { return }
                encryptedCustomTitle = encryptedTitle
            } else {
                encryptedCustomTitle = nil
            }
            if let encodedSourceAnchor {
                guard let encryptedAnchor = encryptString(encodedSourceAnchor) else { return }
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

        let setters: [Setter] = [
            Col.type <- item.pasteboardType.rawValue,
            Col.itemType <- item.itemType.rawValue,
            Col.data <- encryptedData,
            Col.previewData <- encryptedPreviewData,
            Col.ts <- item.timestamp,
            Col.appPath <- item.appPath,
            Col.appName <- encryptedAppName,
            Col.customTitle <- encryptedCustomTitle,
            Col.sourceAnchor <- encryptedSourceAnchor,
            Col.searchText <- encryptedSearchText,
            Col.length <- item.contentLength,
            Col.tagId <- item.tagId,
            Col.blobPath <- blobPathToStore,
            Col.isTemporary <- item.isTemporary,
            Col.isEncrypted <- isSecurityMode,
            Col.receivedFromLan <- item.receivedFromLAN,
            Col.clipboardRepresentations <- storedRepresentations
        ]
        let result: (count: Int, obsoleteBlob: (path: String, directory: URL)?)? = await withDBAsync {
            @Sendable [blobPathToStore] in
            guard !self.encryptionMigrationInProgress,
                  let db = self.db, let table = self.table,
                  Self.database(db, matches: lease) else { return (0, nil) }
            let query = table.filter(Col.id == id)
            let update = query.update(setters)
            var count = 0
            var obsoleteBlob: (String, URL)?
            try db.transaction(.immediate) {
                let oldBlobPath = try db.pluck(query.select(Col.blobPath))?.get(Col.blobPath)
                count = try db.run(update)
                if count > 0, let oldBlobPath, oldBlobPath != blobPathToStore,
                   let directory = Self.databaseStorageDirectory(db) {
                    obsoleteBlob = (oldBlobPath, directory)
                }
            }
            return (count, obsoleteBlob)
        }

        if let result {
            await log.debug("Updated \(result.count) items")
            invalidateSearchCache(ids: [id])  // the updated row's searchText may have changed
            scheduleSemanticEmbeddingUpdate(id: id, searchText: item.searchText)

            if let obsoleteBlob = result.obsoleteBlob {
                // Reclamation waits independently for this update's staging lease to end.
                Task(priority: .utility) {
                    _ = await BlobStorage.shared.removeUnreferenced(paths: [obsoleteBlob.path], in: obsoleteBlob.directory)
                }
            }
        }
    }

    /// Gives a row another text. Its place, title, tag, source and everything else stay as they are in the
    /// database. A row that already has the text takes over a tag and a title it lacks and stays in its place.
    /// Returns the row with the text, or nil if there is none.
    func replaceText(id: Int64, with edited: ClipboardItem) async -> Int64? {
        let isSecurityMode = DeckUserDefaults.securityModeEnabled
        guard !encryptionMigrationInProgress,
              let data = encryptData(edited.data), let searchText = encryptString(edited.searchText) else { return nil }
        var preview: Data?
        if let plain = edited.previewData {
            guard let encrypted = encryptData(plain) else { return nil }
            preview = encrypted
        }
        let setters: [Setter] = [
            Col.uniqueId <- edited.uniqueId,
            Col.type <- edited.pasteboardType.rawValue,
            Col.itemType <- edited.itemType.rawValue,
            Col.data <- data,
            Col.previewData <- preview,
            Col.searchText <- searchText,
            Col.length <- edited.contentLength,
            Col.isEncrypted <- isSecurityMode,
            Col.clipboardRepresentations <- nil
        ]
        let uniqueId = edited.uniqueId
        let kept: Int64? = await withDBAsync { () throws -> Int64? in
            guard !self.encryptionMigrationInProgress,
                  let db = self.db, let table = self.table else { return nil }
            let row = table.filter(Col.id == id)
            let twin = table.filter(Col.uniqueId == uniqueId && Col.id != id)
            let state = [Col.id, Col.ts] as [Expressible] + [Col.tagId, Col.customTitle, Col.isTemporary] as [Expressible]
            var kept: Int64?
            var file: String?
            defer { if let file { Self.removeReceivedFiles(of: [file], using: db) } }
            try db.transaction(.immediate) {
                guard let old = try db.pluck(row.select(state + [Col.uniqueId, Col.type] as [Expressible])) else { return }
                // A file clip that the edit turns into another clip leaves its folder among the received files.
                if try old.get(Col.type) == PasteboardType.fileURL.rawValue, try old.get(Col.uniqueId) != uniqueId { file = try old.get(Col.uniqueId) }
                guard let existing = try db.pluck(twin.select(state)) else {
                    if try db.run(row.update(setters)) > 0 { kept = id }
                    return
                }
                let tag = try existing.get(Col.tagId)
                _ = try db.run(twin.update(
                    Col.ts <- max(try old.get(Col.ts), try existing.get(Col.ts)),
                    Col.tagId <- (tag == -1 ? try old.get(Col.tagId) : tag),
                    Col.customTitle <- (try existing.get(Col.customTitle) ?? old.get(Col.customTitle)),
                    Col.isTemporary <- (try old.get(Col.isTemporary) && existing.get(Col.isTemporary))
                ))
                _ = try db.run(row.delete())
                kept = try existing.get(Col.id)
            }
            return kept
        } ?? nil

        guard let kept else { return nil }
        invalidateSearchCache(ids: [id, kept])
        if kept == id {
            scheduleSemanticEmbeddingUpdate(id: id, searchText: edited.searchText)
        }
        return kept
    }

    func updateItemTag(id: Int64, tagId: Int) async {
        if let count: Int = await withDBAsync({
            guard let db = self.db, let table = self.table else { return 0 }
            var query = table.filter(Col.id == id)
            if tagId == DeckTag.importantTagId {
                query = query.filter(Col.isTemporary == false)
            }
            let update = query.update(Col.tagId <- tagId)
            return try db.run(update)
        }) {
            await log.debug("Updated tag for \(count) items")
        }
    }

    func clearTagFromItems(tagId: Int) async {
        guard tagId != -1 else { return }
        if let count: Int = await withDBAsync({
            guard let db = self.db, let table = self.table else { return 0 }
            let query = table.filter(Col.tagId == tagId)
            return try db.run(query.update(Col.tagId <- -1))
        }) {
            await log.debug("Cleared tag \(tagId) from \(count) items")
            if count > 0 {
                invalidateSearchCache()
            }
        }
    }

    func updateItemTemporary(id: Int64, isTemporary: Bool) async {
        if let count: Int = await withDBAsync({
            guard let db = self.db, let table = self.table else { return 0 }
            var query = table.filter(Col.id == id)
            if isTemporary {
                query = query.filter(Col.tagId != DeckTag.importantTagId)
            }
            let update = query.update(Col.isTemporary <- isTemporary)
            return try db.run(update)
        }) {
            await log.debug("Updated temporary flag for \(count) items")
        }
    }

    func updateCustomTitle(id: Int64, customTitle: String?) async {
        guard !encryptionMigrationInProgress else { return }
        let normalized = ClipboardItem.normalizedCustomTitle(customTitle)
        let isSecurityMode = DeckUserDefaults.securityModeEnabled
        let encryptedTitle: String?

        if isSecurityMode {
            if let normalized {
                guard let encrypted = encryptString(normalized) else {
                    await log.error("Failed to encrypt customTitle for item \(id)")
                    return
                }
                encryptedTitle = encrypted
            } else {
                encryptedTitle = nil
            }
        } else {
            encryptedTitle = normalized
        }

        if let count: Int = await withDBAsync({
            guard !self.encryptionMigrationInProgress,
                  let db = self.db, let table = self.table else { return 0 }
            let query = table.filter(Col.id == id)
            let update = query.update(Col.customTitle <- encryptedTitle)
            return try db.run(update)
        }) {
            if count > 0 {
                invalidateSearchCache(ids: [id])
            }
            await log.debug("Updated customTitle for \(count) items")
        }
    }

    /// Updates an item's searchText (mainly from OCR / file-index backfill).
    /// The FTS index follows automatically via the ClipboardHistory_au trigger.
    /// Uses the background DB queue by default so it does not compete with user interaction for CPU.
    @discardableResult
    func updateSearchText(
        id: Int64, searchText: String, useBackgroundQueue: Bool = true,
        matching identity: OCRItemIdentity? = nil
    ) async -> Bool {
        let isCurrent: @Sendable () -> Bool = {
            guard let identity else { return true }
            return identity.id == id && identity.storageGeneration == self.currentStorageGeneration &&
                identity.isEncrypted == DeckUserDefaults.securityModeEnabled
        }
        guard isCurrent(), !encryptionMigrationInProgress else { return false }

        guard let textToStore = encryptString(searchText) else {
            await log.error("OCR DB: Failed to encrypt searchText for item \(id)")
            return false
        }

        let update: () throws -> Int = {
            guard isCurrent(), !self.encryptionMigrationInProgress,
                  let db = self.db, let table = self.table else { return 0 }
            var filter = Col.id == id
            if let identity {
                filter = filter && (Col.uniqueId == identity.uniqueId) && (Col.isEncrypted == identity.isEncrypted)
            }
            return try db.run(table.filter(filter).update(Col.searchText <- textToStore))
        }
        let count: Int? = useBackgroundQueue
            ? await withDBAsyncBackground(update)
            : await withDBAsync(update)
        guard let count else {
            await log.error("OCR DB: Failed to update searchText for item \(id)")
            return false
        }
        guard count > 0, isCurrent(), !encryptionMigrationInProgress else { return false }

        invalidateSearchCache(ids: [id])
        scheduleSemanticEmbeddingUpdate(id: id, searchText: searchText)
        return true
    }
}
