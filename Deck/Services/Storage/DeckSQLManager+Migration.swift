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
    // MARK: - Encryption Migration

    /// Re-encrypt or decrypt all existing data when security mode changes
    /// - Parameter encrypt: true to encrypt, false to decrypt
    /// - Returns: true if migration succeeded, false if failed
    func migrateEncryption(encrypt: Bool) async -> Bool {
        guard !encryptionMigrationInProgress else { return false }
        encryptionMigrationInProgress = true
        defer { encryptionMigrationInProgress = false }
        guard syncOnDBQueue({ db != nil && table != nil }) else {
            await log.error("Database not initialized for encryption migration")
            return false
        }
        guard let migrationKey = SecurityService.shared.getOrCreateEncryptionKey() else {
            notifyEncryptionFailureIfNeeded()
            await log.error("Encryption migration failed: encryption key unavailable")
            return false
        }
        guard let lease = await BlobStorage.acquireStagingLease() else { return false }
        defer { withExtendedLifetime(lease) {} }

        let vecReadsWereSuspended = dbPathLock.withLock {
            let previous = vecReadsSuspendedForEncryption
            vecReadsSuspendedForEncryption = true
            return previous
        }
        var encryptionMigrated = false
        defer {
            // The caller publishes the new security preference after returning.
            dbPathLock.withLock {
                vecReadsSuspendedForEncryption = encryptionMigrated ? encrypt : vecReadsWereSuspended
            }
        }
        await releaseVectorReader()

        await log.info("Starting encryption migration: encrypt=\(encrypt)")

        let ftsPreferTrigram = syncOnDBQueue { ftsUsesTrigram }
        let shouldRestoreFTSOnFailure = !DeckUserDefaults.securityModeEnabled
        dropFTS5TableAndTriggers(reason: "encryption migration")

        // Batched to avoid loading the whole table into memory
        let batchSize = 100
        var lastId: Int64 = 0
        var totalProcessed = 0
        var hasError = false

        while !hasError {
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
                hasError = true
                break
            }

            if batch.rows.isEmpty {
                break
            }

            let batchSuccess = await withDBAsync {
                guard let db = self.db, Self.database(db, matches: lease) else { return false }
                return self.migrateEncryptionBatch(batch.rows, encrypt: encrypt, using: migrationKey, db: db)
            }

            if batchSuccess != true {
                hasError = true
                break
            }

            totalProcessed += batch.count
            if let lastRow = batch.rows.last, let newLastId = try? lastRow.get(Col.id) {
                if newLastId <= lastId { break }
                lastId = newLastId
            } else {
                break
            }

            // Yield between batches so long scans do not hog the thread.
            await Task.yield()
        }

        if hasError {
            if shouldRestoreFTSOnFailure {
                rebuildFTSIndex(preferTrigram: ftsPreferTrigram, respectSecurityMode: false)
            }
            await log.error("Encryption migration failed after processing \(totalProcessed) items")
            return false
        }

        await log.info("Encryption migration completed: \(totalProcessed) items processed")

        let blobMigrated = await BlobStorage.shared.migrateEncryption(encrypt: encrypt, lease: lease)
        guard blobMigrated else {
            if shouldRestoreFTSOnFailure {
                rebuildFTSIndex(preferTrigram: ftsPreferTrigram, respectSecurityMode: false)
            }
            await log.error("Encryption migration failed: blob migration failed")
            return false
        }

        // Update blob_path rows (the .enc suffix changed)
        let blobPathUpdated = await updateBlobPathsAfterMigration(encrypt: encrypt, lease: lease)
        guard blobPathUpdated else {
            if shouldRestoreFTSOnFailure {
                rebuildFTSIndex(preferTrigram: ftsPreferTrigram, respectSecurityMode: false)
            }
            await log.error("Encryption migration failed: blob_path update failed")
            return false
        }

        await migrateEmbeddingEncryption(encrypt: encrypt, using: migrationKey)

        if !encrypt {
            rebuildFTSIndex(preferTrigram: ftsPreferTrigram, respectSecurityMode: false)
        }

        // Cached decrypted text is stale once the encryption state changes
        invalidateSearchCache()
        encryptionMigrated = true
        return true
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
    ) -> Bool {
        var currentID: Int64?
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
                }
            }
            return true
        } catch {
            if let currentID {
                log.error("Encryption migration batch failed at id=\(currentID): \(error.localizedDescription)")
            } else {
                log.error("Encryption migration batch failed before row id was read: \(error.localizedDescription)")
            }
            log.debug("Encryption migration batch error detail: \(String(reflecting: error))")
            return false
        }
    }

    /// Updates blob_path values after encryption migration (the .enc suffix changes).
    private func updateBlobPathsAfterMigration(encrypt: Bool, lease: BlobStorage.LifecycleLease) async -> Bool {
        let rows: [Row]? = await withDBAsync { () throws -> [Row]? in
            guard let db = self.db, let table = self.table,
                  Self.database(db, matches: lease) else { return nil }
            let query = table.select(Col.id, Col.blobPath)
                .filter(Col.blobPath != nil)
            return Array(try db.prepare(query))
        } ?? nil
        guard let rows else { return false }

        var hasError = false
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
                            hasError = true
                            await log.error("Blob path migration expected migrated file for id=\(id): \(newPath)")
                            continue
                        }
                        // Legacy recovery backups used to copy only Deck.sqlite3. If the user
                        // cleared data after such a backup, restored rows can reference external
                        // blobs that no longer exist. Do not keep suffix-flipping stale paths
                        // around forever; clear the reference so backup/restore and future
                        // security-mode toggles stop treating the row as externally recoverable.
                        await log.warn("Blob path migration found missing blob for id=\(id); clearing stale blob reference")
                        let cleared: Bool = await withDBAsync {
                            guard let db = self.db, let table = self.table,
                                  Self.database(db, matches: lease) else { return false }
                            let updateQuery = table.filter(Col.id == id)
                            return try db.run(updateQuery.update(Col.blobPath <- nil)) > 0
                        } ?? false
                        if !cleared {
                            hasError = true
                        }
                        continue
                    }
                    let updated: Bool = await withDBAsync {
                        guard let db = self.db, let table = self.table,
                              Self.database(db, matches: lease) else { return false }
                        let updateQuery = table.filter(Col.id == id)
                        return try db.run(updateQuery.update(Col.blobPath <- newPath)) > 0
                    } ?? false
                    if !updated {
                        hasError = true
                    }
                }
            } catch {
                hasError = true
                continue
            }
        }
        return !hasError
    }

    private func migrateEmbeddingEncryption(encrypt: Bool, using migrationKey: SymmetricKey) async {
        let tab = Table("ClipboardHistory_embedding")
        let batchSize = 200
        var lastId: Int64 = 0

        while true {
            guard !Task.isCancelled else { break }

            let rows: [Row] = await withDBAsync {
                guard let db = self.db else { return [] }
                let query = tab.select(EmbeddingCol.id, EmbeddingCol.embedding)
                    .filter(EmbeddingCol.id > lastId)
                    .order(EmbeddingCol.id.asc)
                    .limit(batchSize)
                return Array(try db.prepare(query))
            } ?? []

            guard !rows.isEmpty else { break }

            var lastBatchId = lastId
            if let lastRow = rows.last, let id = try? lastRow.get(EmbeddingCol.id) {
                lastBatchId = id
            }
            let batchSuccess = await withDBAsync {
                guard let db = self.db else { return false }
                return self.migrateEmbeddingEncryptionBatch(rows, encrypt: encrypt, using: migrationKey, table: tab, db: db)
            }

            guard batchSuccess == true else { return }
            if lastBatchId <= lastId { break }
            lastId = lastBatchId

            if rows.count < batchSize { break }
            await Task.yield()
        }

        if encrypt {
            dropVecTables()
        } else {
            loadSQLiteVecExtensionIfAvailable()
            if syncOnDBQueue({ vecIndexEnabled }) {
                scheduleVecIndexBackfillIfNeeded()
            }
        }
    }

    private nonisolated func migrateEmbeddingEncryptionBatch(
        _ rows: [Row],
        encrypt: Bool,
        using migrationKey: SymmetricKey,
        table tab: Table,
        db: Connection
    ) -> Bool {
        var shouldAbort = false
        do {
            try db.transaction {
                for row in rows {
                    if shouldAbort { break }
                    do {
                        let id = try row.get(EmbeddingCol.id)
                        let rawEmbedding = try row.get(EmbeddingCol.embedding)

                        let newEmbedding: Data
                        if encrypt {
                            if SecurityService.decryptWithKeySilently(rawEmbedding, using: migrationKey) != nil {
                                newEmbedding = rawEmbedding
                            } else if let encrypted = SecurityService.encryptWithKey(rawEmbedding, using: migrationKey) {
                                newEmbedding = encrypted
                            } else {
                                notifyEncryptionFailureIfNeeded()
                                shouldAbort = true
                                break
                            }
                        } else {
                            newEmbedding = SecurityService.decryptWithKeySilently(rawEmbedding, using: migrationKey) ?? rawEmbedding
                        }

                        let updateQuery = tab.filter(EmbeddingCol.id == id)
                        try db.run(updateQuery.update(EmbeddingCol.embedding <- newEmbedding))
                    } catch {
                        continue
                    }
                }
            }
            return !shouldAbort
        } catch {
            return false
        }
    }

    // MARK: - Storage Migration

    /// Update blob paths in a database file (used during storage migration)
    static func updateBlobPaths(inDatabaseAt dbPath: String, oldBlobsPath: String, newBlobsPath: String) {
        guard let db = try? Connection(dbPath) else {
            log.error("Failed to open database for blob path migration: \(dbPath)")
            return
        }

        do {
            let sql = """
                UPDATE ClipboardHistory
                SET blob_path = REPLACE(blob_path, ?, ?)
                WHERE blob_path IS NOT NULL AND blob_path LIKE ?
            """
            try db.run(sql, oldBlobsPath, newBlobsPath, oldBlobsPath + "%")
            log.info("Blob paths updated in migrated database")
        } catch {
            log.error("Failed to update blob paths: \(error)")
        }
    }

    /// Checkpoint WAL to ensure all transactions are written to the main database file
    /// - Parameter dbPath: Path to the SQLite database
    /// - Returns: true if checkpoint succeeded, false otherwise
    static func checkpointWAL(at dbPath: String) -> Bool {
        guard let db = try? Connection(dbPath) else {
            log.error("Failed to open database for WAL checkpoint: \(dbPath)")
            return false
        }

        do {
            try db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            log.info("WAL checkpoint completed for \(dbPath)")
            return true
        } catch {
            log.warn("Failed to checkpoint WAL: \(error)")
            return false
        }
    }
}
