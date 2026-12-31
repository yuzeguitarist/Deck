// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite
import SQLite3

extension DeckSQLManager {
    /// Checks that the database file exists and is accessible.
    /// Called before DB operations to prevent try! crashes when the file was deleted.
    nonisolated func isDatabaseFileValid() -> Bool {
        let now = Date().timeIntervalSince1970

        // Throttle the expensive filesystem checks on hot paths (search/pagination).
        dbPathLock.lock()
        let cachedPath = currentDBPath
        let lastAt = lastDBFileCheckAt
        let lastResult = lastDBFileCheckResult
        dbPathLock.unlock()

        if now - lastAt < dbFileCheckThrottle {
            return lastResult
        }

        let dbPath: String
        if let cachedPath {
            dbPath = cachedPath
        } else {
            // Fallback: resolve once, then cache.
            let basePath = getStoragePath()
            dbPath = databasePaths(for: basePath).dbPath
            dbPathLock.lock()
            currentDBPath = dbPath
            dbPathLock.unlock()
        }

        let fm = FileManager.default
        let ok = fm.fileExists(atPath: dbPath) && fm.isReadableFile(atPath: dbPath)

        dbPathLock.lock()
        lastDBFileCheckAt = now
        lastDBFileCheckResult = ok
        dbPathLock.unlock()

        return ok
    }

    nonisolated func handleDBError(_ error: Error) {
        let details = extractDBErrorDetails(error)
        let errorMessage = details.message
        let errorCount = syncOnErrorStateQueue {
            consecutiveErrorCount += 1
            lastErrorTime = Date()
            return consecutiveErrorCount
        }

        log.error("DB operation failed (\(errorCount)/\(errorThreshold)): \(errorMessage) (domain=\(details.domain))", code: Int(details.code))
        if details.debug != details.message {
            log.debug("DB error detail: \(details.debug)")
        }

        let isCritical = errorMessage.contains("disk I/O error") ||
                         errorMessage.contains("disk full") ||
                         errorMessage.contains("readonly") ||
                         errorMessage.contains("corrupt") ||
                         details.isCriticalSQLiteCode

        if details.isSQLiteDomain, details.code == SQLITE_OK {
            if !performIntegrityCheck() {
                attemptDBRecovery(reason: "SQLite error 0 with failed integrity check")
            } else {
                syncOnErrorStateQueue {
                    if consecutiveErrorCount >= errorThreshold {
                        consecutiveErrorCount = 0
                    }
                }
            }
            return
        }

        let (shouldNotify, shouldAttemptRecovery) = syncOnErrorStateQueue { () -> (Bool, Bool) in
            if (consecutiveErrorCount >= errorThreshold || isCritical) && !hasNotifiedUser {
                hasNotifiedUser = true
                let shouldAttemptRecovery = details.isSQLiteDomain && isCritical
                return (true, shouldAttemptRecovery)
            }
            return (false, false)
        }

        if shouldAttemptRecovery {
            attemptDBRecovery(reason: "Critical SQLite error")
        }
        if shouldNotify {
            notifyUserOfDBError(errorMessage, isCritical: isCritical)
        }
    }

    private nonisolated func attemptDBRecovery(reason: String) {
        let shouldProceed = syncOnErrorStateQueue {
            if recoveryInProgress {
                return false
            }
            recoveryInProgress = true
            return true
        }
        guard shouldProceed else { return }
        log.warn("Attempting database recovery: \(reason)")
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reinitialize()
            self.syncOnErrorStateQueue {
                self.recoveryInProgress = false
            }
        }
    }

    private struct DBErrorDetails {
        let message: String
        let debug: String
        let domain: String
        let code: Int32
        let isSQLiteDomain: Bool
        let isCriticalSQLiteCode: Bool
    }

    private nonisolated func extractDBErrorDetails(_ error: Error) -> DBErrorDetails {
        let nsError = error as NSError
        var domain = nsError.domain
        var code = Int32(nsError.code)
        var message = nsError.localizedDescription
        let debug = String(reflecting: error)
        // SQLite.swift's `Result` bridges to NSError with code 0 and a generic
        // description, so read the real result code from the enum itself.
        if let result = error as? SQLite.Result {
            domain = "SQLite"
            switch result {
            case let .error(text, primary):
                code = primary
                message = text
            case let .extendedError(text, extended):
                code = extended & 0xFF
                message = text
            }
        }
        let isSQLiteDomain = domain.lowercased().contains("sqlite")
        let criticalCodes: Set<Int32> = [
            SQLITE_IOERR,
            SQLITE_CORRUPT,
            SQLITE_NOTADB,
            SQLITE_READONLY,
            SQLITE_CANTOPEN,
            SQLITE_FULL
        ]
        let isCriticalSQLiteCode = isSQLiteDomain && criticalCodes.contains(code)
        return DBErrorDetails(
            message: message,
            debug: debug,
            domain: domain,
            code: code,
            isSQLiteDomain: isSQLiteDomain,
            isCriticalSQLiteCode: isCriticalSQLiteCode
        )
    }

    nonisolated func notifyUserOfDBError(_ message: String, isCritical: Bool) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: .databaseError,
                object: nil,
                userInfo: [
                    "message": message,
                    "isCritical": isCritical
                ]
            )
        }
    }

    func resetErrorState() {
        syncOnErrorStateQueue {
            consecutiveErrorCount = 0
            hasNotifiedUser = false
            lastErrorTime = nil
        }
    }

    func checkDatabaseHealth() -> (isHealthy: Bool, message: String) {
        guard syncOnDBQueue({ db != nil }) else {
            return (false, NSLocalizedString("数据库连接未建立", comment: "Database health: connection not established"))
        }

        let canWrite = withDB {
            guard let db = self.db else { return false }
            return (try db.scalar("SELECT 1") as? Int64) == 1
        } ?? false

        if !canWrite {
            return (false, NSLocalizedString("数据库无法正常访问", comment: "Database health: cannot access"))
        }

        let recentErrorCount = syncOnErrorStateQueue { consecutiveErrorCount }
        if recentErrorCount > 0 {
            return (
                false,
                String.localizedStringWithFormat(
                    NSLocalizedString("最近有 %d 次数据库操作失败", comment: "Database health: recent error count"),
                    recentErrorCount
                )
            )
        }

        // Lightweight integrity check (for user-initiated diagnosis)
        if !performIntegrityCheck() {
            return (false, NSLocalizedString("数据库完整性检查未通过", comment: "Database health: integrity check failed"))
        }

        return (true, NSLocalizedString("数据库运行正常", comment: "Database health: healthy"))
    }

    /// Lightweight startup probe that reads page 1 and `sqlite_schema` root without
    /// scanning every B-tree page in the database. Any failure falls back to the synchronous
    /// `PRAGMA quick_check` + backup restore path before initialization completes.
    nonisolated func probeDatabaseHeaderAndSchema() -> Bool {
        syncOnDBQueue {
            guard let db else { return false }
            do {
                _ = try db.scalar("SELECT count(*) FROM sqlite_schema")
                return true
            } catch {
                log.warn("Database header/schema probe failed: \(error.localizedDescription)")
                return false
            }
        }
    }

    nonisolated func shouldRunPeriodicIntegrityCheck() -> Bool {
        #if DEBUG
        if MemOptIsolation.isActive {
            return true
        }
        #endif
        if let lastRun = UserDefaults.standard.object(forKey: integrityCheckLastRunKey) as? Date {
            return Date().timeIntervalSince(lastRun) >= integrityCheckInterval
        }
        return true
    }

    /// Runs the periodic full B-tree `PRAGMA quick_check` on the background maintenance queue
    /// after cold open completes so startup does not stall behind a full-file scan.
    nonisolated func scheduleDeferredStartupIntegrityCheck(for connection: Connection) {
        let expectedConnection = WeakWriterConnection(connection)
        Task.detached(priority: .utility) { [weak self] in
            do {
                try await Task.sleep(for: .seconds(4), tolerance: .seconds(1))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.dbBackgroundQueue.async(qos: .utility, flags: .enforceQoS) { [weak self] in
                guard let self, let expected = expectedConnection.value, self.db === expected else { return }
                let verdict = self.integrityVerdictRepairingVectorIndex()
                if verdict == .ok {
                    #if DEBUG
                    let isolated = MemOptIsolation.isActive
                    #else
                    let isolated = false
                    #endif
                    if !isolated {
                        UserDefaults.standard.set(Date(), forKey: self.integrityCheckLastRunKey)
                    }
                }
                if !Self.verdictAllowsUse(verdict) {
                    self.attemptDBRecovery(reason: "Deferred startup integrity check failed")
                } else if let db = self.db {
                    _ = try? db.run("PRAGMA mmap_size = 0")
                    _ = try? db.run("PRAGMA mmap_size = 134217728")
                    _ = sqlite3_db_release_memory(db.handle)
                    _ = try? db.run("PRAGMA shrink_memory")
                }
            }
        }
    }

    nonisolated func performIntegrityCheckIfNeeded(force: Bool = false) -> Bool {
        #if DEBUG
        if MemOptIsolation.isActive {
            return performIntegrityCheck()
        }
        #endif
        if !force {
            if let lastRun = UserDefaults.standard.object(forKey: integrityCheckLastRunKey) as? Date {
                if Date().timeIntervalSince(lastRun) < integrityCheckInterval {
                    return true
                }
            }
        }

        let verdict = integrityVerdictRepairingVectorIndex()
        if verdict == .ok {
            UserDefaults.standard.set(Date(), forKey: integrityCheckLastRunKey)
        }
        return Self.verdictAllowsUse(verdict)
    }

    private nonisolated func performIntegrityCheck() -> Bool {
        Self.verdictAllowsUse(integrityVerdictRepairingVectorIndex())
    }

    /// Only proven damage to primary data counts as a failure. A check that could
    /// not run (busy, I/O) must never lead to restoring an older backup.
    private nonisolated static func verdictAllowsUse(_ verdict: SQLiteIntegrity.Verdict) -> Bool {
        switch verdict {
        case .ok:
            return true
        case .unavailable(let reason):
            log.warn("Database integrity check could not run: \(reason)")
            return true
        case .derivedOnly(let objects):
            // History itself is intact. Restoring an older backup would lose newer
            // items; the vector index rebuilds itself when its queries fail.
            log.error("Vector index still damaged after salvage: \(objects.joined(separator: ", "))")
            return true
        case .corrupt(let messages):
            log.warn("Database integrity check failed: \(messages.prefix(5).joined(separator: " | "))")
            return false
        }
    }

    private nonisolated func isVectorIndexObject(_ name: String) -> Bool {
        name.hasPrefix(vecTableBaseName)
    }

    /// The vec0 tables are derived from `ClipboardHistory_embedding`. When they are
    /// the only damaged objects, drop them; the backfill rebuilds them later.
    private nonisolated func integrityVerdictRepairingVectorIndex() -> SQLiteIntegrity.Verdict {
        syncOnDBQueue {
            guard let db else { return .unavailable(reason: "no open connection") }
            let isDerived: (String) -> Bool = { [vecTableBaseName] in $0.hasPrefix(vecTableBaseName) }
            let verdict = SQLiteIntegrity.check(db.handle, isDerived: isDerived)
            guard case .derivedOnly(let objects) = verdict else { return verdict }
            log.warn("Vector index damaged (\(objects.joined(separator: ", "))); dropping it for rebuild")
            finalizeCachedStatements()
            do {
                try SQLiteIntegrity.dropDerivedObjects(db.handle, isDerived: isDerived)
            } catch {
                log.error("Vector index salvage failed: \(error)")
            }
            resetVecRuntimeState()
            return SQLiteIntegrity.check(db.handle, isDerived: isDerived)
        }
    }

    // MARK: - Backup and Recovery

    func getDatabaseRecoveryBackupPath() -> String {
        let basePath = getStoragePath()
        return databasePaths(for: basePath).backupPath
    }

    func createDatabaseRecoveryBackupNow(synchronous: Bool = false) {
        let basePath = getStoragePath()
        let paths = databasePaths(for: basePath)
        backupDatabaseIfNeeded(
            dbPath: paths.dbPath,
            backupPath: paths.backupPath,
            force: true,
            synchronous: synchronous
        )
    }

    func deleteDatabaseRecoveryBackup() {
        let basePath = getStoragePath()
        let backupPath = databasePaths(for: basePath).backupPath
        removeRecoveryBackupFiles(at: backupPath)
    }

    func restoreDatabaseRecoveryBackupNow() -> Bool {
        guard !encryptionMigrationInProgress else {
            log.warn("Recovery backup restore skipped because encryption migration is active")
            return false
        }
        guard DeckUserDefaults.databaseAutoBackupEnabled else {
            log.warn("Recovery backup restore skipped because automatic backup is disabled")
            return false
        }
        let basePath = getStoragePath()
        let paths = databasePaths(for: basePath)
        guard FileManager.default.fileExists(atPath: paths.backupPath) else {
            log.warn("Recovery backup restore skipped because backup file is missing")
            return false
        }

        // Acquire the exclusive lifecycle lease BEFORE entering dbQueue (with bounded retries so
        // transient shared staging leases from active blob inserts can complete without failing restore).
        let storageURL = URL(fileURLWithPath: basePath, isDirectory: true)
        var acquiredLease: BlobStorage.LifecycleLease?
        for attempt in 0..<20 {
            if let lease = BlobStorage.LifecycleLease.acquire(in: storageURL, operation: LOCK_EX | LOCK_NB) {
                acquiredLease = lease
                break
            }
            if attempt < 19 {
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        guard let lease = acquiredLease else {
            log.warn("Recovery backup restore skipped because storage is busy")
            return false
        }
        defer { withExtendedLifetime(lease) {} }

        let restored = syncOnDBQueue {
            closeReadOnlyDatabase()
            finalizeCachedStatements()
            db = nil
            table = nil
            publishSearchTopologySnapshot()
            // Preserve the replaced database in Recovered/ so items written since the last backup
            // are never discarded outright (S11).
            return restoreDatabaseFromBackup(
                dbPath: paths.dbPath,
                backupPath: paths.backupPath,
                preserveDamagedCopy: true,
                existingLease: lease
            )
        }
        let reopened = reinitialize(forceIntegrityCheck: restored)
        guard restored && reopened else {
            log.error("Recovery backup restore did not finish cleanly (restored=\(restored), reopened=\(reopened))")
            return false
        }
        clearMissingBlobReferences(reason: "recovery backup restore")
        rebuildFTSIndex()
        return true
    }

    nonisolated func removeRecoveryBackupFiles(at backupPath: String) {
        let fileManager = FileManager.default
        let tempPath = backupPath + ".tmp"
        let blobsBackupPath = recoveryBlobsBackupPath(for: backupPath)
        let blobsTempPath = blobsBackupPath + ".tmp"
        if fileManager.fileExists(atPath: backupPath) {
            try? fileManager.removeItem(atPath: backupPath)
        }
        if fileManager.fileExists(atPath: tempPath) {
            try? fileManager.removeItem(atPath: tempPath)
        }
        if fileManager.fileExists(atPath: blobsBackupPath) {
            try? fileManager.removeItem(atPath: blobsBackupPath)
        }
        if fileManager.fileExists(atPath: blobsTempPath) {
            try? fileManager.removeItem(atPath: blobsTempPath)
        }
    }

    /// Removes displaced recovery copies under `Recovered/` (called when toggling Security Mode
    /// or clearing history so plaintext/stale displaced databases never outlive encryption changes).
    func deleteDisplacedRecoveryCopies() {
        let recoveredDir = URL(fileURLWithPath: getStoragePath(), isDirectory: true)
            .appendingPathComponent("Recovered", isDirectory: true)
        if FileManager.default.fileExists(atPath: recoveredDir.path) {
            try? FileManager.default.removeItem(at: recoveredDir)
        }
    }
    
    /// Backs up the database if needed (file copy; default every 24 hours, `force` ignores the interval).
    /// - Warning: A failed backup does not affect normal database operation.
    nonisolated func backupDatabaseIfNeeded(
        dbPath: String,
        backupPath: String,
        force: Bool = false,
        synchronous: Bool = false
    ) {
        guard DeckUserDefaults.databaseAutoBackupEnabled else { return }
        guard !encryptionMigrationInProgress else { return }
        guard FileManager.default.fileExists(atPath: dbPath) else { return }

        if !force, let attrs = try? FileManager.default.attributesOfItem(atPath: backupPath),
           let modDate = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(modDate) < backupInterval {
            return
        }

        let dbURL = URL(fileURLWithPath: dbPath)
        let backupURL = URL(fileURLWithPath: backupPath)
        let tempURL = URL(fileURLWithPath: backupPath + ".tmp")
        let blobsURL = URL(fileURLWithPath: blobsDirectoryPath(for: dbURL.deletingLastPathComponent().path), isDirectory: true)
        let blobsBackupURL = URL(fileURLWithPath: recoveryBlobsBackupPath(for: backupPath), isDirectory: true)
        let blobsTempURL = URL(fileURLWithPath: recoveryBlobsBackupPath(for: backupPath) + ".tmp", isDirectory: true)

        let copyBlock: @Sendable (_ requiresBlobSnapshot: Bool, _ db: Connection) -> Void = { requiresBlobSnapshot, db in
            do {
                if FileManager.default.fileExists(atPath: tempURL.path) {
                    try FileManager.default.removeItem(at: tempURL)
                }
                if FileManager.default.fileExists(atPath: blobsTempURL.path) {
                    try FileManager.default.removeItem(at: blobsTempURL)
                }

                let hasBlobs = self.directoryExists(at: blobsURL)
                if requiresBlobSnapshot, !hasBlobs {
                    throw NSError(domain: "DeckSQL", code: -31, userInfo: [
                        NSLocalizedDescriptionKey: "Database references external blobs but Blobs directory is missing"
                    ])
                }
                if hasBlobs {
                    try FileManager.default.copyItem(at: blobsURL, to: blobsTempURL)
                }

                // A file copy of a live WAL database can be torn; VACUUM INTO is a
                // consistent snapshot and is verified before it replaces the old backup.
                try SQLiteIntegrity.writeVerifiedSnapshot(of: db.handle, to: tempURL)
                try self.commitStagedDatabaseAndBlobSnapshot(
                    databaseURL: backupURL,
                    stagedDatabaseURL: tempURL,
                    blobsURL: blobsBackupURL,
                    stagedBlobsURL: hasBlobs ? blobsTempURL : nil,
                    removeExistingBlobsIfNoStage: true
                )
                log.info("Database backup updated")
            } catch {
                log.warn("Failed to backup database: \(error.localizedDescription)")
                if FileManager.default.fileExists(atPath: tempURL.path) {
                    try? FileManager.default.removeItem(at: tempURL)
                }
                if FileManager.default.fileExists(atPath: blobsTempURL.path) {
                    try? FileManager.default.removeItem(at: blobsTempURL)
                }
            }
        }

        let backupBlock: @Sendable () -> Void = { [weak self] in
            guard let self, let db = self.db else { return }
            guard !self.encryptionMigrationInProgress else { return }
            // Coordinate with encryption migration's exclusive lifecycle lease before touching Blobs.
            guard let lease = BlobStorage.LifecycleLease.acquire(
                in: dbURL.deletingLastPathComponent(), operation: LOCK_SH | LOCK_NB
            ) else {
                log.debug("Database backup skipped because an exclusive storage lifecycle lease is active")
                return
            }
            defer { withExtendedLifetime(lease) {} }
            let blobState = self.referencedBlobState(in: db)
            if let missingPath = blobState.firstMissingPath {
                log.warn("Database backup skipped because referenced blob file is missing: \(missingPath)")
                return
            }
            self.finalizeCachedStatements()
            copyBlock(blobState.hasReferences, db)
        }

        if synchronous {
            syncOnDBQueue {
                backupBlock()
            }
        } else {
            dbQueue.async {
                backupBlock()
            }
        }
    }

    /// Snapshot the live writer, including committed WAL pages still in use by readers.
    nonisolated func writeStorageSnapshot(to destination: URL, under lease: BlobStorage.LifecycleLease) throws {
        try syncOnDBQueue {
            guard let db, Self.database(db, matches: lease), !encryptionMigrationInProgress else {
                throw CocoaError(.fileLocking)
            }
            finalizeCachedStatements()
            try SQLiteIntegrity.writeVerifiedSnapshot(of: db.handle, to: destination)
        }
    }

    /// Keeps the displaced database and its WAL available after a restore.
    private nonisolated func makeDatabasePreservationDirectory(for dbPath: String) throws -> URL {
        let fileManager = FileManager.default
        let root = URL(fileURLWithPath: dbPath).deletingLastPathComponent()
            .appendingPathComponent("Recovered", isDirectory: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let directory = root.appendingPathComponent("displaced-\(stamp)-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        // The WAL is copied, not moved, so a failed restore leaves it in place.
        let walPath = dbPath + "-wal"
        if fileManager.fileExists(atPath: walPath) {
            try fileManager.copyItem(
                atPath: walPath,
                toPath: directory.appendingPathComponent(URL(fileURLWithPath: walPath).lastPathComponent).path
            )
        }
        return directory
    }

    /// A protected history can only be restored with its key. Copies, search and everything else go on when the person allows it.
    private nonisolated func reopenOnceKeyIsThere() {
        Task { @MainActor in
            _ = await SecurityService.historyKey.loadOnceAllowed()
            guard !Self.initLock.withLock({ Self.isInitialized }) else { return }
            reinitialize()
            await DeckDataStore.shared.loadInitialData()
        }
    }

    nonisolated func restoreDatabaseFromBackup(
        dbPath: String,
        backupPath: String,
        preserveDamagedCopy: Bool = false,
        existingLease: BlobStorage.LifecycleLease? = nil
    ) -> Bool {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: backupPath) else { return false }

        let dbURL = URL(fileURLWithPath: dbPath)
        // Hold an exclusive non-blocking lease while replacing Deck.sqlite3 and Blobs so concurrent
        // blob writers or cleanup sweeps cannot interleave with recovery (S10).
        let ownedLease: BlobStorage.LifecycleLease?
        if existingLease == nil {
            guard let lease = BlobStorage.LifecycleLease.acquire(
                in: dbURL.deletingLastPathComponent(), operation: LOCK_EX | LOCK_NB
            ) else { return false }
            ownedLease = lease
        } else {
            ownedLease = nil
        }
        defer { withExtendedLifetime(ownedLease) {} }
        let backupURL = URL(fileURLWithPath: backupPath)
        let tempURL = URL(fileURLWithPath: dbPath + ".restore")
        let blobsURL = URL(fileURLWithPath: blobsDirectoryPath(for: dbURL.deletingLastPathComponent().path), isDirectory: true)
        let blobsBackupURL = URL(fileURLWithPath: recoveryBlobsBackupPath(for: backupPath), isDirectory: true)
        let blobsTempURL = URL(fileURLWithPath: blobsURL.path + ".restore", isDirectory: true)
        guard !hasIncompleteRecoverySwap(databaseURL: dbURL, blobsURL: blobsURL) else { return false }
        defer {
            if !hasIncompleteRecoverySwap(databaseURL: dbURL, blobsURL: blobsURL) {
                removeRecoveryStaging(databaseURL: tempURL, blobsURL: blobsTempURL)
            }
        }
        do {
            guard removeRecoveryStaging(databaseURL: tempURL, blobsURL: blobsTempURL) else { return false }
            let encrypt = DeckUserDefaults.securityModeEnabled
            let key = encrypt ? SecurityService.historyKey.key : nil
            if encrypt && key == nil {
                log.warn("Encrypted recovery backup restore waits for the encryption key")
                reopenOnceKeyIsThere()
                return false
            }
            try fileManager.copyItem(at: backupURL, to: tempURL)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
            // Validate backup integrity BEFORE touching the live database or creating preservation copies (S10).
            guard SQLiteIntegrity.isValidBackup(at: tempURL, isDerived: isVectorIndexObject) else {
                throw NSError(domain: "DeckSQL", code: -32, userInfo: [
                    NSLocalizedDescriptionKey: "Recovery backup failed SQLite integrity verification"
                ])
            }
            let hasBlobBackup = directoryExists(at: blobsBackupURL)
            if let key {
                try prepareEncryptedRecoveryBackup(
                    at: tempURL,
                    sourceBlobs: hasBlobBackup ? blobsBackupURL : blobsURL,
                    stagedBlobs: blobsTempURL,
                    liveBlobs: blobsURL,
                    using: key
                )
                // The staging connection is closed. Verify the exact standalone file
                // that will be installed, with no sidecars carried over from staging.
                guard ["-wal", "-shm", "-journal"].allSatisfy({
                    !fileManager.fileExists(atPath: tempURL.path + $0)
                }), SQLiteIntegrity.isValidBackup(at: tempURL, isDerived: isVectorIndexObject) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            } else if hasBlobBackup {
                try fileManager.copyItem(at: blobsBackupURL, to: blobsTempURL)
            }
            let replacesBlobs = encrypt || hasBlobBackup
            let preservationURL = preserveDamagedCopy ? try makeDatabasePreservationDirectory(for: dbPath) : nil
            if let preservationURL, !replacesBlobs, directoryExists(at: blobsURL) {
                // Older backups may lack a blob snapshot. Keep the live blobs with the
                // displaced DB as well, so future cleanup cannot orphan its attachments.
                try fileManager.copyItem(
                    at: blobsURL, to: preservationURL.appendingPathComponent(blobsURL.lastPathComponent, isDirectory: true)
                )
            }
            try commitStagedDatabaseAndBlobSnapshot(
                databaseURL: dbURL,
                stagedDatabaseURL: tempURL,
                blobsURL: blobsURL,
                stagedBlobsURL: replacesBlobs ? blobsTempURL : nil,
                removeExistingBlobsIfNoStage: false,
                preserveReplacedIn: preservationURL
            )
            if let preservationURL {
                log.info("Displaced database kept at \(preservationURL.path)")
            }
            if replacesBlobs {
                // Wait for stale thumbnails to be removed before exposing restored blobs.
                HistoryThumbnailStore.removeAllSync()
            }
            cleanupSQLiteSidecarFiles(for: dbPath)
            if replacesBlobs {
                log.info("Blob recovery backup restored")
            } else {
                log.warn("Recovery backup has no blob snapshot; restored database may reference missing external blobs")
            }
            log.info("Database restored from backup")
            return true
        } catch {
            log.error("Failed to restore database from backup: \(error.localizedDescription)")
            // A failed rollback can leave the only surviving copy in Recovered.
            return false
        }
    }

    nonisolated func prepareRecoveryStorageForStartup(dbPath: String) -> Bool {
        let databaseURL = URL(fileURLWithPath: dbPath)
        let directory = databaseURL.deletingLastPathComponent()
        let blobsURL = URL(fileURLWithPath: blobsDirectoryPath(for: directory.path), isDirectory: true)
        guard let lease = BlobStorage.LifecycleLease.acquire(in: directory, operation: LOCK_EX | LOCK_NB) else {
            return !hasIncompleteRecoverySwap(databaseURL: databaseURL, blobsURL: blobsURL)
        }
        defer { withExtendedLifetime(lease) {} }
        guard !hasIncompleteRecoverySwap(databaseURL: databaseURL, blobsURL: blobsURL) else { return false }
        removeRecoveryStaging(
            databaseURL: URL(fileURLWithPath: dbPath + ".restore"),
            blobsURL: URL(fileURLWithPath: blobsURL.path + ".restore", isDirectory: true)
        )
        return true
    }

    /// With a rollback file and an unfinished staged install, neither side of
    /// the pair can be discarded or repaired as an independently missing file.
    private nonisolated func hasIncompleteRecoverySwap(databaseURL: URL, blobsURL: URL) -> Bool {
        let fm = FileManager.default
        let directory = databaseURL.deletingLastPathComponent()
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return true }
        let dbPrefix = ".\(databaseURL.lastPathComponent).rollback-"
        let blobsPrefix = ".\(blobsURL.lastPathComponent).rollback-"
        let hasDatabaseRollback = names.contains { $0.hasPrefix(dbPrefix) }
        let hasBlobsRollback = names.contains { $0.hasPrefix(blobsPrefix) }
        guard hasDatabaseRollback || hasBlobsRollback else { return false }
        return fm.fileExists(atPath: databaseURL.path + ".restore")
            || fm.fileExists(atPath: blobsURL.path + ".restore")
            || (hasDatabaseRollback && !fm.fileExists(atPath: databaseURL.path))
            || (hasBlobsRollback && !fm.fileExists(atPath: blobsURL.path))
    }

    @discardableResult
    private nonisolated func removeRecoveryStaging(databaseURL: URL, blobsURL: URL) -> Bool {
        let fm = FileManager.default
        let paths = ["", "-wal", "-shm", "-journal"].map { databaseURL.path + $0 } + [blobsURL.path]
        var removed = true
        for path in paths where fm.fileExists(atPath: path) {
            do {
                try fm.removeItem(atPath: path)
            } catch {
                removed = false
                log.warn("Could not remove interrupted restore staging: \(error.localizedDescription)")
            }
        }
        return removed
    }

    private nonisolated func cleanupSQLiteSidecarFiles(for dbPath: String) {
        let fileManager = FileManager.default
        let walPath = dbPath + "-wal"
        let shmPath = dbPath + "-shm"
        if fileManager.fileExists(atPath: walPath) {
            try? fileManager.removeItem(atPath: walPath)
        }
        if fileManager.fileExists(atPath: shmPath) {
            try? fileManager.removeItem(atPath: shmPath)
        }
    }
}
