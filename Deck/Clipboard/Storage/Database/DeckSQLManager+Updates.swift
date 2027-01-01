// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
@preconcurrency import SQLite
import SQLite3

extension DeckSQLManager {
    /// The deletion decision uses the committed row, whether live or held by an undo gesture.
    nonisolated struct DeletionState: Sendable {
        let id: Int64
        let uniqueId: String
        let tagId: Int
        let isTemporary: Bool
    }

    nonisolated func deletionState(_ row: Row) throws -> DeletionState {
        let id = try row.get(Col.id)
        let stored = try row.get(Col.uniqueId)
        return try DeletionState(
            id: id, uniqueId: stored.isEmpty ? pendingUniqueIdBackfill[id] ?? stored : stored,
            tagId: row.get(Col.tagId), isTemporary: row.get(Col.isTemporary)
        )
    }

    /// - Parameter isUpkeep: Nobody asked for it, so the clip stays on the person's other devices.
    func delete(
        filter: @escaping @Sendable (DeckSQLManager) -> SQLite.Expression<Bool>,
        eligible: (@Sendable (DeletionState) -> Bool)? = nil,
        isUpkeep: Bool = false,
        canBeginDeletion: (@Sendable () -> Bool)? = nil
    ) async -> DeletionResult? {
        let result = await withDBAsync { () throws -> DeletionResult? in
            guard canBeginDeletion?() != false, let db = self.db, let table = self.table else { return nil }
            do {
                let query = table.filter(filter(self))
                return try self.deleteRows(query, using: db, isUpkeep: isUpkeep, canBeginDeletion: canBeginDeletion) {
                    guard let eligible else { return nil }
                    let rows = try db.prepareRowIterator(query.select(Col.id, Col.uniqueId, Col.tagId, Col.isTemporary))
                    var count = 0
                    while let row = try rows.failableNext() {
                        guard try eligible(self.deletionState(row)) else { throw CancellationError() }
                        count += 1
                    }
                    return count
                }
            } catch is CancellationError {
                return nil
            }
        } ?? nil
        if let result, result.count > 0 {
            invalidateSearchCache(ids: Array(result.ids))
            await log.debug("Deleted \(result.count) items")
        }
        return result
    }

    nonisolated func deleteRows(
        _ query: Table,
        using db: Connection,
        isUpkeep: Bool,
        canBeginDeletion: (@Sendable () -> Bool)? = nil,
        beforeDeleting: () throws -> Int? = { nil }
    ) throws -> DeletionResult {
        let deletion = query.delete()
        var ids = Set<Int64>()
        var blobPaths: [String] = []
        var files: [String] = []

        // Only rows actually removed by this statement can leave the caches or release files.
        func remove() throws {
            let rows = try db.prepareRowIterator(
                deletion.template + " RETURNING id, blob_path, CASE WHEN type = ? THEN unique_id END AS file_id",
                bindings: deletion.bindings + [PasteboardType.fileURL.rawValue]
            )
            let fileID = SQLite.Expression<String?>("file_id")
            while let row = try rows.failableNext() {
                ids.insert(try row.get(Col.id))
                if let path = try row.get(Col.blobPath) { blobPaths.append(path) }
                if let file = try row.get(fileID), !file.isEmpty { files.append(file) }
            }
        }
        try db.transaction(.immediate) {
            let expected = try beforeDeleting()
            // Acquiring the writer transaction or snapshotting rows may have outlasted the request.
            guard canBeginDeletion?() != false else { throw CancellationError() }
            if isUpkeep { try Self.keepingToThisMac(db, remove) } else { try remove() }
            if let expected, ids.count != expected { throw CancellationError() }
        }
        for id in ids { pendingUniqueIdBackfill[id] = nil }
        Self.removeReceivedFiles(of: files, using: db)
        return DeletionResult(ids: ids, blobPaths: blobPaths, storageDirectory: blobPaths.isEmpty ? nil : Self.databaseStorageDirectory(db))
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
        await delete(filter: { _ in Col.id == id }, isUpkeep: isUpkeep, canBeginDeletion: canBeginDeletion)
    }

    /// Resolve the identity assigned during decoding on the writer queue, where backfill commits it.
    nonisolated func historyIdentity(_ uniqueId: String) -> SQLite.Expression<Bool> {
        let persisted = Col.uniqueId != "" && Col.uniqueId == uniqueId
        guard let pending = pendingUniqueIdBackfill.first(where: { $0.value == uniqueId }) else { return persisted }
        return persisted || (Col.id == pending.key && Col.uniqueId == "")
    }

    /// Calls back with the time that the clip has in the database now, whether or not it took the new one.
    nonisolated func recordPasteTimestamp(
        row: HistoryRowID, uniqueId: String, timestamp: Int64, completion: @escaping @MainActor (Int64?) -> Void
    ) {
        // Submit timestamps in the same order as the paste calls.
        dbQueue.async { [weak self] in
            var stored: Int64?
            if let self, self.currentStorageGeneration == row.storageGeneration, let db = self.db, let table = self.table {
                let clip = table.filter(Col.id == row.id && self.historyIdentity(uniqueId))
                self.withDB { _ = try db.run(clip.filter(Col.ts != timestamp).update(Col.ts <- timestamp)) }
                stored = self.withDB { try db.pluck(clip.select(Col.ts))?.get(Col.ts) } ?? nil
            }
            DispatchQueue.main.async { [stored] in completion(stored) }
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
        // Before the lease, which others wait for: macOS may be asking the person.
        guard let cipher = await SecurityService.prepareKey() else { return }
        // What the item loads from the history is read before anything suspends, while the key is in the memory.
        let payloadData = item.data
        var dataToStore = payloadData
        var previewData = item.resolvedPreviewData()
        var blobPathToStore = item.blobPath
        let representationData = item.resolvedRepresentationData()
        guard !item.hasRepresentationData || representationData != nil else { return }
        let loadedData = blobPathToStore == nil && !item.hasFullData ? item.loadFullData() : nil

        let requiresLease = needsBlobLease(for: item, hasFullData: item.hasFullData)
        let lease = requiresLease ? await BlobStorage.acquireStagingLease() : nil
        guard !encryptionMigrationInProgress else { return }
        guard item.blobPath == nil || lease != nil else { return }
        defer { withExtendedLifetime(lease) {} }

        // Keep update behavior aligned with insert, including blob storage handling.
        if item.itemType == .image, item.hasFullData, payloadData.count > Const.largeBlobThreshold {
            // Large updates can also be triggered from UI flows (e.g., edits / reprocessing).
            // Persist off the caller's executor to keep UI responsive.
            if let lease, let path = await BlobStorage.shared.storeAsync(
                data: payloadData,
                uniqueId: item.uniqueId,
                key: cipher.key,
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
                key: cipher.key,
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
        } else if let loadedData {
            dataToStore = loadedData
        }

        guard let sealed = sealedColumns(
            of: item, data: dataToStore, previewData: previewData, representationData: representationData, cipher: cipher
        ) else { return }

        let setters: [Setter] = [
            Col.type <- item.pasteboardType.rawValue,
            Col.itemType <- item.itemType.rawValue,
            Col.data <- sealed.data,
            Col.previewData <- sealed.previewData,
            Col.ts <- item.timestamp,
            Col.appPath <- item.appPath,
            Col.appName <- sealed.appName,
            Col.customTitle <- sealed.customTitle,
            Col.sourceAnchor <- sealed.sourceAnchor,
            Col.searchText <- sealed.searchText,
            Col.length <- item.contentLength,
            Col.tagId <- item.tagId,
            Col.blobPath <- blobPathToStore,
            Col.isTemporary <- item.isTemporary,
            Col.isEncrypted <- cipher.isEncrypting,
            Col.receivedFromLan <- item.receivedFromLAN,
            Col.clipboardRepresentations <- sealed.representationData
        ]
        let result: (count: Int, obsoleteBlob: (path: String, directory: URL)?)? = await withDBAsync {
            @Sendable [blobPathToStore] in
            guard !self.encryptionMigrationInProgress, cipher.isCurrent,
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
    func replaceText(_ original: HistoryRowID, matching originalUniqueId: String, with edited: ClipboardItem) async -> Int64? {
        let id = original.id
        guard let cipher = await SecurityService.prepareKey(), !encryptionMigrationInProgress,
              let data = cipher.seal(edited.data), let searchText = cipher.seal(edited.searchText) else { return nil }
        var preview: Data?
        if let plain = edited.previewData {
            guard let encrypted = cipher.seal(plain) else { return nil }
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
            Col.isEncrypted <- cipher.isEncrypting,
            Col.clipboardRepresentations <- nil
        ]
        let uniqueId = edited.uniqueId
        let kept: Int64? = await withDBAsync { () throws -> Int64? in
            guard !self.encryptionMigrationInProgress, cipher.isCurrent,
                  let db = self.db, let table = self.table else { return nil }
            let row = table.filter(Col.id == id && self.historyIdentity(originalUniqueId))
            let twin = table.filter(Col.uniqueId == uniqueId && Col.id != id)
            let state = [Col.id, Col.ts] as [Expressible] + [Col.tagId, Col.customTitle, Col.isTemporary] as [Expressible]
            var kept: Int64?
            var file: String?
            defer { if let file { Self.removeReceivedFiles(of: [file], using: db) } }
            try db.transaction(.immediate) {
                guard self.currentStorageGeneration == original.storageGeneration,
                      let old = try db.pluck(row.select(state + [Col.uniqueId, Col.type] as [Expressible])) else { return }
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

        guard let kept, currentStorageGeneration == original.storageGeneration else { return nil }
        invalidateSearchCache(ids: [id, kept])
        if kept == id {
            scheduleSemanticEmbeddingUpdate(id: id, searchText: edited.searchText)
        }
        return kept
    }

    /// Returns the rows that have the tag now.
    @discardableResult
    func updateItemTags(
        ids: [Int64], tagId: Int, storageGeneration: UInt64 = DeckSQLManager.shared.currentStorageGeneration
    ) async -> [Int64] {
        await withDBAsync {
            guard self.currentStorageGeneration == storageGeneration,
                  let db = self.db, let table = self.table else { return [] }
            var changed: [Int64] = []
            try db.transaction(.immediate) {
                for id in ids {
                    var query = table.filter(Col.id == id)
                    if tagId == DeckTag.importantTagId {
                        query = query.filter(Col.isTemporary == false)
                    }
                    if try db.run(query.update(Col.tagId <- tagId)) > 0 { changed.append(id) }
                }
            }
            return changed
        } ?? []
    }

    /// The tag deletion travels in its own document. Clearing references on this Mac is not
    /// a new decision about each clip. Queue the cleanup before the local number can be reused.
    nonisolated func clearTagFromItems(tagId: Int) {
        let generation = currentStorageGeneration
        dbQueue.async { [weak self] in
            guard let self, self.currentStorageGeneration == generation else { return }
            self.withDB {
                guard let db = self.db, let table = self.table else { return }
                try db.transaction(.immediate) {
                    try Self.keepingToThisMac(db) {
                        _ = try db.run(table.filter(Col.tagId == tagId).update(Col.tagId <- -1))
                    }
                }
                self.invalidateSearchCache()
            }
        }
    }

    @discardableResult
    func updateItemTemporary(
        id: Int64, isTemporary: Bool, storageGeneration: UInt64 = DeckSQLManager.shared.currentStorageGeneration
    ) async -> Bool {
        await withDBAsync {
            guard self.currentStorageGeneration == storageGeneration,
                  let db = self.db, let table = self.table else { return false }
            var query = table.filter(Col.id == id)
            if isTemporary {
                query = query.filter(Col.tagId != DeckTag.importantTagId)
            }
            return try db.run(query.update(Col.isTemporary <- isTemporary)) > 0
        } == true
    }

    func updateCustomTitle(id: Int64, customTitle: String?) async {
        guard let cipher = await SecurityService.prepareKey(), !encryptionMigrationInProgress else { return }
        let normalized = ClipboardItem.normalizedCustomTitle(customTitle)
        let encryptedTitle = normalized.flatMap { cipher.seal($0) }
        guard normalized == nil || encryptedTitle != nil else {
            await log.error("Failed to encrypt customTitle for item \(id)")
            return
        }

        if let count: Int = await withDBAsync({
            guard !self.encryptionMigrationInProgress, cipher.isCurrent,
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
        let cipher = await SecurityService.prepareKey()
        guard isCurrent(), !encryptionMigrationInProgress else { return false }

        guard let textToStore = cipher?.seal(searchText) else {
            await log.error("OCR DB: Failed to encrypt searchText for item \(id)")
            return false
        }

        let update: () throws -> Int = {
            guard isCurrent(), !self.encryptionMigrationInProgress, cipher?.isCurrent == true,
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
