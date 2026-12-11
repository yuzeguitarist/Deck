// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
import CryptoKit

extension DeckSQLManager {
    // MARK: - Encryption Migration

    /// Re-encrypt or decrypt all existing data when security mode changes.
    /// Keeps `encryptionMigrationInProgress` and the exclusive `BlobStorage.LifecycleLease` held
    /// throughout `beforePublish` (template migration, backup/snapshot cleanup, and publishing the
    /// `securityModeEnabled` flag) so no concurrent clipboard/template/backup write can interleave
    /// in a mixed encryption state.
    func migrateEncryption(
        encrypt: Bool,
        beforePublish: (@MainActor (SymmetricKey) async -> Bool)? = nil
    ) async -> Bool {
        guard beginEncryptionMigration() else { return false }
        defer { encryptionMigrationInProgress = false }
        // Drain any writes already enqueued on the writer queue before locking and migrating (S05).
        _ = await withDBAsync { true }
        guard syncOnDBQueue({ db != nil && table != nil }) else {
            await log.error("Database not initialized for encryption migration")
            return false
        }
        let key = DeckUserDefaults.securityModeEnabled
            ? SecurityService.shared.existingEncryptionKey()
            : SecurityService.shared.getOrCreateEncryptionKey()
        guard let migrationKey = key else {
            notifyEncryptionFailureIfNeeded()
            await log.error("Encryption migration failed: encryption key unavailable")
            return false
        }
        // Hold an exclusive lifecycle lease for the full migration so concurrent blob writers,
        // maintenance sweeps, imports, or restores cannot interleave with encryption state changes (S05).
        guard let lease = await BlobStorage.acquireExclusiveLease() else { return false }
        defer { withExtendedLifetime(lease) {} }

        let vecReadsWereSuspended = dbPathLock.withLock {
            let previous = vecReadsSuspendedForEncryption
            vecReadsSuspendedForEncryption = true
            return previous
        }
        var encryptionMigrated = false
        defer {
            dbPathLock.withLock {
                vecReadsSuspendedForEncryption = encryptionMigrated ? encrypt : vecReadsWereSuspended
            }
        }
        await releaseVectorReader()

        await log.info("Starting encryption migration: encrypt=\(encrypt)")

        let ftsPreferTrigram = syncOnDBQueue { ftsUsesTrigram }
        let shouldRestoreFTSOnFailure = !DeckUserDefaults.securityModeEnabled
        dropFTS5TableAndTriggers(reason: "encryption migration")

        let rowMigration = await migrateAllHistoryRows(encrypt: encrypt, using: migrationKey, lease: lease)
        guard rowMigration.succeeded else {
            if !rowMigration.migratedIds.isEmpty {
                _ = await migrateAllHistoryRows(
                    encrypt: !encrypt,
                    using: migrationKey,
                    lease: lease,
                    onlyIds: rowMigration.migratedIds,
                    allowCancellation: false
                )
            }
            if shouldRestoreFTSOnFailure {
                rebuildFTSIndex(preferTrigram: ftsPreferTrigram, respectSecurityMode: false)
            }
            await log.error("Encryption migration failed while migrating history rows")
            return false
        }

        let blobResult = await BlobStorage.shared.migrateEncryption(encrypt: encrypt, lease: lease)
        guard blobResult.succeeded else {
            if !rowMigration.migratedIds.isEmpty {
                _ = await migrateAllHistoryRows(
                    encrypt: !encrypt,
                    using: migrationKey,
                    lease: lease,
                    onlyIds: rowMigration.migratedIds,
                    allowCancellation: false
                )
            }
            if shouldRestoreFTSOnFailure {
                rebuildFTSIndex(preferTrigram: ftsPreferTrigram, respectSecurityMode: false)
            }
            await log.error("Encryption migration failed: blob migration failed")
            return false
        }

        // Update blob_path rows atomically in a single transaction so partial failures leave zero dangling staged paths.
        let blobPathUpdated = await updateBlobPathsAfterMigration(encrypt: encrypt, lease: lease)
        guard blobPathUpdated else {
            _ = await BlobStorage.shared.removeMigratedPaths(blobResult.writtenPaths)
            if !rowMigration.migratedIds.isEmpty {
                _ = await migrateAllHistoryRows(
                    encrypt: !encrypt,
                    using: migrationKey,
                    lease: lease,
                    onlyIds: rowMigration.migratedIds,
                    allowCancellation: false
                )
            }
            if shouldRestoreFTSOnFailure {
                rebuildFTSIndex(preferTrigram: ftsPreferTrigram, respectSecurityMode: false)
            }
            await log.error("Encryption migration failed: blob_path update failed")
            return false
        }

        let embeddingMigration = await migrateEmbeddingEncryption(encrypt: encrypt, using: migrationKey, lease: lease)
        guard embeddingMigration.succeeded else {
            if !embeddingMigration.migratedIds.isEmpty {
                _ = await migrateEmbeddingEncryption(
                    encrypt: !encrypt,
                    using: migrationKey,
                    lease: lease,
                    onlyIds: embeddingMigration.migratedIds,
                    allowCancellation: false
                )
            }
            _ = await updateBlobPathsAfterMigration(encrypt: !encrypt, lease: lease)
            _ = await BlobStorage.shared.removeMigratedPaths(blobResult.writtenPaths)
            if !rowMigration.migratedIds.isEmpty {
                _ = await migrateAllHistoryRows(
                    encrypt: !encrypt,
                    using: migrationKey,
                    lease: lease,
                    onlyIds: rowMigration.migratedIds,
                    allowCancellation: false
                )
            }
            if shouldRestoreFTSOnFailure {
                rebuildFTSIndex(preferTrigram: ftsPreferTrigram, respectSecurityMode: false)
            }
            await log.error("Encryption migration failed: embedding migration failed")
            return false
        }

        if let beforePublish {
            let published = await beforePublish(migrationKey)
            guard published else {
                await log.error("Encryption migration beforePublish failed; rolling back database, blobs, and embeddings")
                if !embeddingMigration.migratedIds.isEmpty {
                    _ = await migrateEmbeddingEncryption(
                        encrypt: !encrypt,
                        using: migrationKey,
                        lease: lease,
                        onlyIds: embeddingMigration.migratedIds,
                        allowCancellation: false
                    )
                }
                _ = await updateBlobPathsAfterMigration(encrypt: !encrypt, lease: lease)
                _ = await BlobStorage.shared.removeMigratedPaths(blobResult.writtenPaths)
                if !rowMigration.migratedIds.isEmpty {
                    _ = await migrateAllHistoryRows(
                        encrypt: !encrypt,
                        using: migrationKey,
                        lease: lease,
                        onlyIds: rowMigration.migratedIds,
                        allowCancellation: false
                    )
                }
                if shouldRestoreFTSOnFailure {
                    rebuildFTSIndex(preferTrigram: ftsPreferTrigram, respectSecurityMode: false)
                }
                return false
            }
        }

        // Only remove original unmigrated blob files AFTER DB, templates, and flag are committed.
        let cleanedOldBlobs = await BlobStorage.shared.removeMigratedPaths(blobResult.oldPathsToDelete)
        if !cleanedOldBlobs {
            await log.error("Encryption migration committed, but some legacy blob files could not be removed")
        }

        if !encrypt {
            rebuildFTSIndex(preferTrigram: ftsPreferTrigram, respectSecurityMode: false)
        }

        // Cached decrypted text is stale once the encryption state changes
        invalidateSearchCache()
        encryptionMigrated = true
        return true
    }

    private func migrateAllHistoryRows(
        encrypt: Bool,
        using migrationKey: SymmetricKey,
        lease: BlobStorage.LifecycleLease,
        onlyIds: Set<Int64>? = nil,
        allowCancellation: Bool = true
    ) async -> (succeeded: Bool, migratedIds: Set<Int64>) {
        let batchSize = 100
        var lastId: Int64 = 0
        var totalProcessed = 0
        var migratedIds = Set<Int64>()

        while true {
            if allowCancellation && Task.isCancelled {
                return (false, migratedIds)
            }
            let batchResult = await withDBAsync { () throws -> (rows: [Row], count: Int)? in
                guard let db = self.db, let table = self.table,
                      Self.database(db, matches: lease) else { return nil }
                let query = table
                    .select(Col.id, Col.data, Col.previewData, Col.searchText, Col.appName, Col.customTitle, Col.sourceAnchor, Col.isEncrypted, Col.clipboardRepresentations)
                    .filter(Col.id > lastId)
                    .filter(Col.isEncrypted != encrypt)
                    .order(Col.id.asc)
                    .limit(batchSize)
                let rows = Array(try db.prepare(query))
                return (rows, rows.count)
            } ?? nil

            guard let batch = batchResult else {
                await log.error("Encryption migration row scan failed after processing \(totalProcessed) items")
                return (false, migratedIds)
            }

            if batch.rows.isEmpty {
                await log.info("Encryption migration rows completed: \(totalProcessed) items processed (encrypt=\(encrypt))")
                return (true, migratedIds)
            }

            let rowsToMigrate: [Row]
            if let onlyIds {
                rowsToMigrate = batch.rows.filter { row in
                    guard let id = try? row.get(Col.id) else { return false }
                    return onlyIds.contains(id)
                }
            } else {
                rowsToMigrate = batch.rows
            }

            if !rowsToMigrate.isEmpty {
                let batchIds = await withDBAsync { () -> [Int64]? in
                    guard let db = self.db, Self.database(db, matches: lease) else { return nil }
                    return self.migrateEncryptionBatch(rowsToMigrate, encrypt: encrypt, using: migrationKey, db: db)
                } ?? nil

                guard let committedIds = batchIds else {
                    await log.error("Encryption migration batch failed after processing \(totalProcessed) items")
                    return (false, migratedIds)
                }
                migratedIds.formUnion(committedIds)
            }

            totalProcessed += batch.count
            if let lastRow = batch.rows.last, let newLastId = try? lastRow.get(Col.id) {
                if newLastId <= lastId { break }
                lastId = newLastId
            } else {
                break
            }

            await Task.yield()
        }
        return (true, migratedIds)
    }

    /// Executes the transaction body from a nonisolated context. Under Swift 6's
    /// default MainActor isolation, creating the SQLite transaction closure inside
    /// `migrateEncryption(...)` makes SQLite.swift execute an actor-isolated block
    /// on `com.deck.sqlite.queue.*`, which trips libdispatch's queue assertion.
    private nonisolated func migrateEncryptionBatch(
        _ rows: [Row],
        encrypt: Bool,
        using migrationKey: SymmetricKey,
        db: Connection
    ) -> [Int64]? {
        var currentID: Int64?
        var committedIds: [Int64] = []
        committedIds.reserveCapacity(rows.count)
        do {
            try db.transaction {
                let updateStatement = try db.prepare("""
                    UPDATE ClipboardHistory
                    SET data = ?,
                        preview_data = ?,
                        search_text = ?,
                        app_name = ?,
                        custom_title = ?,
                        source_anchor = ?,
                        clipboard_representations = ?,
                        is_encrypted = ?
                    WHERE id = ?
                    """)
                let targetEncryptedValue = encrypt ? 1 : 0

                for row in rows {
                    let id = try row.get(Col.id)
                    currentID = id
                    let rawData = try row.get(Col.data)
                    let rawPreviewData = try row.get(Col.previewData)
                    let rawRepresentations = try row.get(Col.clipboardRepresentations)
                    let rawSearchText = try row.get(Col.searchText)
                    let rawAppName = try row.get(Col.appName)
                    let rawCustomTitle = try row.get(Col.customTitle)
                    let rawSourceAnchor = try row.get(Col.sourceAnchor)
                    let rawIsEncrypted = (try? row.get(Col.isEncrypted)) ?? false

                    let newData: Data
                    let newPreviewData: Data?
                    let newSearchText: String
                    let newAppName: String
                    let newCustomTitle: String?
                    let newSourceAnchor: String?

                    if encrypt {
                        guard !rawIsEncrypted else { continue }
                        guard let encryptedData = encryptDataForMigration(rawData, using: migrationKey) else {
                            notifyEncryptionFailureIfNeeded()
                            throw NSError(domain: "DeckSQL", code: -10, userInfo: nil)
                        }
                        newData = encryptedData
                        if let rawPreviewData {
                            guard let encryptedPreview = encryptDataForMigration(rawPreviewData, using: migrationKey) else {
                                notifyEncryptionFailureIfNeeded()
                                throw NSError(domain: "DeckSQL", code: -11, userInfo: nil)
                            }
                            newPreviewData = encryptedPreview
                        } else {
                            newPreviewData = nil
                        }
                        guard let encryptedSearch = encryptStringForMigration(rawSearchText, using: migrationKey) else {
                            notifyEncryptionFailureIfNeeded()
                            throw NSError(domain: "DeckSQL", code: -12, userInfo: nil)
                        }
                        newSearchText = encryptedSearch
                        guard let encryptedAppName = encryptStringForMigration(rawAppName, using: migrationKey) else {
                            notifyEncryptionFailureIfNeeded()
                            throw NSError(domain: "DeckSQL", code: -13, userInfo: nil)
                        }
                        newAppName = encryptedAppName
                        if let rawCustomTitle {
                            guard let encryptedTitle = encryptStringForMigration(rawCustomTitle, using: migrationKey) else {
                                notifyEncryptionFailureIfNeeded()
                                throw NSError(domain: "DeckSQL", code: -15, userInfo: nil)
                            }
                            newCustomTitle = encryptedTitle
                        } else {
                            newCustomTitle = nil
                        }
                        if let rawSourceAnchor {
                            guard let encryptedAnchor = encryptStringForMigration(rawSourceAnchor, using: migrationKey) else {
                                notifyEncryptionFailureIfNeeded()
                                throw NSError(domain: "DeckSQL", code: -14, userInfo: nil)
                            }
                            newSourceAnchor = encryptedAnchor
                        } else {
                            newSourceAnchor = nil
                        }
                    } else {
                        guard rawIsEncrypted else { continue }
                        guard let decryptedData = decryptDataForMigration(rawData, using: migrationKey) else {
                            throw NSError(domain: "DeckSQL", code: -16, userInfo: nil)
                        }
                        newData = decryptedData

                        if let rawPreviewData {
                            guard let decryptedPreview = decryptDataForMigration(rawPreviewData, using: migrationKey) else {
                                throw NSError(domain: "DeckSQL", code: -17, userInfo: nil)
                            }
                            newPreviewData = decryptedPreview
                        } else {
                            newPreviewData = nil
                        }

                        guard let maybeDecryptedSearch = decryptStringForMigration(rawSearchText, using: migrationKey) else {
                            throw NSError(domain: "DeckSQL", code: -18, userInfo: nil)
                        }
                        newSearchText = maybeDecryptedSearch

                        guard let maybeDecryptedAppName = decryptStringForMigration(rawAppName, using: migrationKey) else {
                            throw NSError(domain: "DeckSQL", code: -19, userInfo: nil)
                        }
                        newAppName = maybeDecryptedAppName

                        if let rawCustomTitle {
                            guard let maybeDecryptedTitle = decryptStringForMigration(rawCustomTitle, using: migrationKey) else {
                                throw NSError(domain: "DeckSQL", code: -20, userInfo: nil)
                            }
                            newCustomTitle = maybeDecryptedTitle
                        } else {
                            newCustomTitle = nil
                        }

                        if let rawSourceAnchor {
                            guard let maybeDecryptedAnchor = decryptStringForMigration(rawSourceAnchor, using: migrationKey) else {
                                throw NSError(domain: "DeckSQL", code: -21, userInfo: nil)
                            }
                            newSourceAnchor = maybeDecryptedAnchor
                        } else {
                            newSourceAnchor = nil
                        }
                    }

                    let representationBinding: Binding?
                    if let rawRepresentations {
                        let migrated = encrypt
                            ? encryptDataForMigration(rawRepresentations, using: migrationKey)
                            : decryptDataForMigration(rawRepresentations, using: migrationKey)
                        guard let migrated else {
                            throw NSError(domain: "DeckSQL", code: -22, userInfo: nil)
                        }
                        representationBinding = SQLite.Blob(bytes: [UInt8](migrated))
                    } else {
                        representationBinding = nil
                    }

                    let dataBinding: Binding? = SQLite.Blob(bytes: [UInt8](newData))
                    let previewBinding: Binding?
                    if let newPreviewData {
                        previewBinding = SQLite.Blob(bytes: [UInt8](newPreviewData))
                    } else {
                        previewBinding = nil
                    }
                    try updateStatement.run([
                        dataBinding,
                        previewBinding,
                        newSearchText,
                        newAppName,
                        newCustomTitle,
                        newSourceAnchor,
                        representationBinding,
                        targetEncryptedValue,
                        id
                    ])
                    committedIds.append(id)
                }
            }
            return committedIds
        } catch {
            if let currentID {
                log.error("Encryption migration batch failed at id=\(currentID): \(error.localizedDescription)")
            } else {
                log.error("Encryption migration batch failed before row id was read: \(error.localizedDescription)")
            }
            log.debug("Encryption migration batch error detail: \(String(reflecting: error))")
            return nil
        }
    }

    /// Updates blob_path values atomically in a single transaction after encryption migration (the .enc suffix changes).
    private func updateBlobPathsAfterMigration(encrypt: Bool, lease: BlobStorage.LifecycleLease) async -> Bool {
        let rows: [Row]? = await withDBAsync { () throws -> [Row]? in
            guard let db = self.db, let table = self.table,
                  Self.database(db, matches: lease) else { return nil }
            let query = table.select(Col.id, Col.blobPath)
                .filter(Col.blobPath != nil)
            return Array(try db.prepare(query))
        } ?? nil
        guard let rows else { return false }

        var updates: [(id: Int64, newPath: String?)] = []
        updates.reserveCapacity(rows.count)
        for row in rows {
            do {
                let id = try row.get(Col.id)
                guard let oldPath = try row.get(Col.blobPath) else { continue }

                let newPath: String
                if encrypt {
                    newPath = oldPath.hasSuffix(".enc") ? oldPath : "\(oldPath).enc"
                } else {
                    newPath = oldPath.hasSuffix(".enc") ? String(oldPath.dropLast(4)) : oldPath
                }

                if newPath != oldPath {
                    let oldFileExists = FileManager.default.fileExists(atPath: oldPath)
                    let newFileExists = FileManager.default.fileExists(atPath: newPath)
                    if !newFileExists {
                        if oldFileExists {
                            await log.error("Blob path migration expected migrated file for id=\(id): \(newPath)")
                            return false
                        }
                        await log.warn("Blob path migration found missing blob for id=\(id); clearing stale blob reference")
                        updates.append((id: id, newPath: nil))
                        continue
                    }
                    updates.append((id: id, newPath: newPath))
                }
            } catch {
                return false
            }
        }
        guard !updates.isEmpty else { return true }
        let updatesSnapshot = updates
        return await withDBAsync {
            guard let db = self.db, let table = self.table,
                  Self.database(db, matches: lease) else { return false }
            return self.applyBlobPathUpdates(updatesSnapshot, table: table, db: db)
        } ?? false
    }

    private nonisolated func applyBlobPathUpdates(
        _ updates: [(id: Int64, newPath: String?)],
        table: Table,
        db: Connection
    ) -> Bool {
        do {
            try db.transaction(.immediate) {
                for update in updates {
                    let query = table.filter(Col.id == update.id)
                    let changed = try db.run(query.update(Col.blobPath <- update.newPath))
                    if changed == 0 {
                        throw NSError(domain: "DeckSQL", code: -39, userInfo: nil)
                    }
                }
            }
            return true
        } catch {
            log.error("Atomic blob path migration update failed: \(error.localizedDescription)")
            return false
        }
    }

    private func migrateEmbeddingEncryption(
        encrypt: Bool,
        using migrationKey: SymmetricKey,
        lease: BlobStorage.LifecycleLease,
        onlyIds: Set<Int64>? = nil,
        allowCancellation: Bool = true
    ) async -> (succeeded: Bool, migratedIds: Set<Int64>) {
        // Drop plaintext vector index tables BEFORE encrypting embeddings so an interrupted
        // migration never leaves plaintext vec0 tables behind (S02).
        if encrypt {
            guard dropVecTables() else {
                await log.error("Embedding encryption migration aborted: failed to drop plaintext vec0 tables")
                return (false, [])
            }
        }

        let tab = Table("ClipboardHistory_embedding")
        let batchSize = 200
        var lastId: Int64 = 0
        var migratedIds = Set<Int64>()

        while true {
            if allowCancellation && Task.isCancelled { return (false, migratedIds) }

            let fetchedRows: [Row]? = await withDBAsync { () throws -> [Row]? in
                guard let db = self.db, Self.database(db, matches: lease) else { return nil }
                let query = tab.select(EmbeddingCol.id, EmbeddingCol.textHash, EmbeddingCol.embedding)
                    .filter(EmbeddingCol.id > lastId)
                    .order(EmbeddingCol.id.asc)
                    .limit(batchSize)
                return Array(try db.prepare(query))
            } ?? nil

            guard let rows = fetchedRows else {
                await log.error("Embedding encryption migration failed while reading batch after id=\(lastId)")
                return (false, migratedIds)
            }

            guard !rows.isEmpty else { break }

            guard let lastRow = rows.last, let lastBatchId = try? lastRow.get(EmbeddingCol.id), lastBatchId > lastId else {
                await log.error("Embedding encryption migration failed: invalid batch cursor")
                return (false, migratedIds)
            }

            let rowsToMigrate: [Row]
            if let onlyIds {
                rowsToMigrate = rows.filter { row in
                    guard let id = try? row.get(EmbeddingCol.id) else { return false }
                    return onlyIds.contains(id)
                }
            } else {
                rowsToMigrate = rows
            }

            if !rowsToMigrate.isEmpty {
                let batchIds = await withDBAsync { () -> [Int64]? in
                    guard let db = self.db, Self.database(db, matches: lease) else { return nil }
                    return self.migrateEmbeddingEncryptionBatch(rowsToMigrate, encrypt: encrypt, using: migrationKey, table: tab, db: db)
                } ?? nil

                guard let committedIds = batchIds else { return (false, migratedIds) }
                migratedIds.formUnion(committedIds)
            }
            lastId = lastBatchId

            if rows.count < batchSize { break }
            await Task.yield()
        }

        if !encrypt {
            loadSQLiteVecExtensionIfAvailable()
            if syncOnDBQueue({ vecIndexEnabled }) {
                scheduleVecIndexBackfillIfNeeded()
            }
        }
        return (true, migratedIds)
    }

    private nonisolated func migrateEmbeddingEncryptionBatch(
        _ rows: [Row],
        encrypt: Bool,
        using migrationKey: SymmetricKey,
        table tab: Table,
        db: Connection
    ) -> [Int64]? {
        var committedIds: [Int64] = []
        committedIds.reserveCapacity(rows.count)
        do {
            try db.transaction {
                for row in rows {
                    let id = try row.get(EmbeddingCol.id)
                    let rawTextHash = try row.get(EmbeddingCol.textHash)
                    let rawEmbedding = try row.get(EmbeddingCol.embedding)

                    let newEmbedding: Data
                    let newTextHash: String
                    if encrypt {
                        if SecurityService.decryptWithKeySilently(rawEmbedding, using: migrationKey) != nil {
                            newEmbedding = rawEmbedding
                        } else if let encrypted = SecurityService.encryptWithKey(rawEmbedding, using: migrationKey) {
                            newEmbedding = encrypted
                        } else {
                            notifyEncryptionFailureIfNeeded()
                            throw NSError(domain: "DeckSQL", code: -40, userInfo: nil)
                        }

                        if rawTextHash.hasPrefix(Self.encryptedTextHashPrefix),
                           Self.decodeStoredTextHash(rawTextHash, key: migrationKey) != nil {
                            newTextHash = rawTextHash
                        } else if let encryptedHash = Self.encodeTextHash(rawTextHash, using: migrationKey) {
                            newTextHash = encryptedHash
                        } else {
                            notifyEncryptionFailureIfNeeded()
                            throw NSError(domain: "DeckSQL", code: -41, userInfo: nil)
                        }
                    } else {
                        let hashWasEncrypted = rawTextHash.hasPrefix(Self.encryptedTextHashPrefix)
                        if hashWasEncrypted {
                            guard let decryptedHash = Self.decodeStoredTextHash(rawTextHash, key: migrationKey) else {
                                throw NSError(domain: "DeckSQL", code: -42, userInfo: nil)
                            }
                            newTextHash = decryptedHash
                        } else {
                            newTextHash = rawTextHash
                        }

                        if let decrypted = SecurityService.decryptWithKeySilently(rawEmbedding, using: migrationKey) {
                            newEmbedding = decrypted
                        } else if hashWasEncrypted {
                            throw NSError(domain: "DeckSQL", code: -43, userInfo: nil)
                        } else {
                            newEmbedding = rawEmbedding
                        }
                    }

                    guard newTextHash != rawTextHash || newEmbedding != rawEmbedding else { continue }
                    let updateQuery = tab.filter(EmbeddingCol.id == id)
                    try db.run(updateQuery.update(
                        EmbeddingCol.textHash <- newTextHash,
                        EmbeddingCol.embedding <- newEmbedding
                    ))
                    committedIds.append(id)
                }
            }
            return committedIds
        } catch {
            log.error("Embedding encryption migration batch failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Runs on the restore staging file. No read or write uses the live history connection.
    nonisolated func prepareEncryptedRecoveryBackup(
        at databaseURL: URL,
        sourceBlobs: URL,
        stagedBlobs: URL,
        liveBlobs: URL,
        using key: SymmetricKey
    ) throws {
        let db = try Connection(databaseURL.path)
        guard try db.scalar("PRAGMA journal_mode = DELETE") as? String == "delete" else {
            throw CocoaError(.fileWriteUnknown)
        }
        try db.run("PRAGMA secure_delete = ON")
        try db.run("PRAGMA temp_store = MEMORY")
        try SQLiteIntegrity.dropDerivedObjects(db.handle) {
            $0 == "ClipboardHistory_fts" || $0.hasPrefix("ClipboardHistory_fts_") || $0.hasPrefix(vecTableBaseName)
        }

        let history = Table("ClipboardHistory")
        let columns = Set(try SQLiteIntegrity.strings(db.handle, "SELECT name FROM pragma_table_info('ClipboardHistory')"))
        let hasEncryptionFlag = columns.contains("is_encrypted")
        // Backups before these columns were introduced get the same defaults as a normal schema upgrade.
        for (name, type) in [
            ("source_anchor", "TEXT"), ("custom_title", "TEXT"), ("clipboard_representations", "BLOB"),
            ("blob_path", "TEXT"), ("is_encrypted", "INTEGER NOT NULL DEFAULT 0")
        ] where !columns.contains(name) {
            try db.run("ALTER TABLE ClipboardHistory ADD COLUMN \(name) \(type)")
        }

        var rewrittenPayloads = false
        let rowQuery = history.select(
            Col.id, Col.data, Col.previewData, Col.searchText, Col.appName,
            Col.customTitle, Col.sourceAnchor, Col.isEncrypted, Col.clipboardRepresentations
        )
        var lastId: Int64 = 0
        while true {
            let rows = Array(try db.prepare(rowQuery.filter(Col.id > lastId).order(Col.id.asc).limit(100)))
            guard let lastRow = rows.last else { break }
            var plaintext: [Row] = []
            for row in rows {
                let id = try row.get(Col.id)
                let marked = try row.get(Col.isEncrypted)
                if marked || !hasEncryptionFlag {
                    if try recoveredRowAuthenticates(row, required: marked, using: key) {
                        if !marked {
                            try db.run(history.filter(Col.id == id).update(Col.isEncrypted <- true))
                        }
                        continue
                    }
                }
                plaintext.append(row)
            }
            if !plaintext.isEmpty {
                guard migrateEncryptionBatch(plaintext, encrypt: true, using: key, db: db) != nil else {
                    throw CocoaError(.fileWriteUnknown)
                }
                rewrittenPayloads = true
            }
            lastId = try lastRow.get(Col.id)
        }

        if try db.scalar("SELECT 1 FROM sqlite_schema WHERE name = 'ClipboardHistory_embedding'") != nil {
            let embeddings = Table("ClipboardHistory_embedding")
            var lastEmbeddingId: Int64 = 0
            while true {
                let rows = Array(try db.prepare(
                    embeddings.select(EmbeddingCol.id, EmbeddingCol.textHash, EmbeddingCol.embedding)
                        .filter(EmbeddingCol.id > lastEmbeddingId).order(EmbeddingCol.id.asc).limit(200)
                ))
                guard let lastRow = rows.last else { break }
                for row in rows {
                    let hash = try row.get(EmbeddingCol.textHash)
                    if hash.hasPrefix(Self.encryptedTextHashPrefix) {
                        guard Self.decodeStoredTextHash(hash, key: key) != nil,
                              SecurityService.decryptWithKeySilently(try row.get(EmbeddingCol.embedding), using: key) != nil else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                    }
                }
                guard let changed = migrateEmbeddingEncryptionBatch(rows, encrypt: true, using: key, table: embeddings, db: db) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                rewrittenPayloads = rewrittenPayloads || !changed.isEmpty
                lastEmbeddingId = try lastRow.get(EmbeddingCol.id)
            }
        }

        try stageEncryptedRecoveryBlobs(db: db, history: history, from: sourceBlobs, to: stagedBlobs, liveBlobs: liveBlobs, using: key)
        // Reclaim free pages that may still hold legacy plaintext, after the last rewrite.
        if rewrittenPayloads {
            try db.run("VACUUM")
        }
    }

    private nonisolated func recoveredRowAuthenticates(_ row: Row, required: Bool, using key: SymmetricKey) throws -> Bool {
        let binary = try [row.get(Col.data), row.get(Col.previewData), row.get(Col.clipboardRepresentations)]
        let text = try [
            row.get(Col.searchText), row.get(Col.appName), row.get(Col.customTitle), row.get(Col.sourceAnchor)
        ]
        let binaryChecks = binary.compactMap { $0 }.filter { !$0.isEmpty }.map {
            SecurityService.decryptWithKeySilently($0, using: key) != nil
        }
        let textChecks = text.compactMap { $0 }.filter { !$0.isEmpty }.map {
            decryptStringForMigration($0, using: key) != nil
        }
        let checks = binaryChecks + textChecks
        if !required && !checks.contains(true) { return false }
        guard !checks.contains(false) else { throw CocoaError(.fileReadCorruptFile) }
        return true
    }

    private nonisolated func stageEncryptedRecoveryBlobs(
        db: Connection, history: Table, from source: URL, to staging: URL, liveBlobs: URL, using key: SymmetricKey
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let paths = Array(try db.prepare(history.select(distinct: Col.blobPath).filter(Col.blobPath != nil)))
        var outputSources: [String: String] = [:]
        for row in paths {
            guard let path = try row.get(Col.blobPath), !path.isEmpty else { continue }
            let recorded = URL(fileURLWithPath: path).standardizedFileURL
            // A backup may have been written under a previous storage root.
            guard recorded.deletingLastPathComponent().lastPathComponent == liveBlobs.lastPathComponent else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let name = recorded.lastPathComponent
            let encrypted = name.hasSuffix(".enc")
            let outputName = encrypted ? name : name + ".enc"
            if let previous = outputSources[outputName] {
                guard previous == name else { throw CocoaError(.fileReadCorruptFile) }
            } else {
                let input = source.appendingPathComponent(name)
                let values = try input.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
                let bytes = try Data(contentsOf: input, options: .mappedIfSafe)
                let output = staging.appendingPathComponent(outputName)
                if encrypted {
                    guard SecurityService.decryptWithKeySilently(bytes, using: key) != nil else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    try fm.copyItem(at: input, to: output)
                } else {
                    guard let ciphertext = SecurityService.encryptWithKey(bytes, using: key) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    try ciphertext.write(to: output, options: .atomic)
                }
                outputSources[outputName] = name
            }
            let livePath = liveBlobs.appendingPathComponent(outputName).path
            if livePath != path {
                try db.run(history.filter(Col.blobPath == path).update(Col.blobPath <- livePath))
            }
        }
    }

    // MARK: - Storage Migration

    /// Update blob paths in a database file (used during storage migration)
    @discardableResult
    static func updateBlobPaths(inDatabaseAt dbPath: String, oldBlobsPath: String, newBlobsPath: String) -> Bool {
        guard let db = try? Connection(dbPath) else {
            log.error("Failed to open database for blob path migration: \(dbPath)")
            return false
        }

        do {
            let table = Table("ClipboardHistory")
            try db.transaction(.immediate) {
                let rows = Array(try db.prepare(
                    table.select(Col.id, Col.blobPath).filter(Col.blobPath != nil)
                ))
                for row in rows {
                    let id = try row.get(Col.id)
                    guard let path = try row.get(Col.blobPath),
                          let updated = StorageSecurityHelpers.rewriteBlobPath(
                              path,
                              oldBlobsPath: oldBlobsPath,
                              newBlobsPath: newBlobsPath
                          ) else {
                        continue
                    }
                    try db.run(table.filter(Col.id == id).update(Col.blobPath <- updated))
                }
            }
            log.info("Blob paths updated in migrated database")
            return true
        } catch {
            log.error("Failed to update blob paths: \(error)")
            return false
        }
    }

    /// Checkpoint WAL to ensure all transactions are written to the main database file
    /// - Parameter dbPath: Path to the SQLite database
    /// - Returns: true only if SQLite reported busy == 0 and all WAL frames were checkpointed (S08)
    static func checkpointWAL(at dbPath: String) -> Bool {
        let ok = StorageSecurityHelpers.checkpointWAL(at: dbPath)
        if ok {
            log.info("WAL checkpoint completed for \(dbPath)")
        } else {
            log.warn("WAL checkpoint incomplete or failed for \(dbPath)")
        }
        return ok
    }
}
