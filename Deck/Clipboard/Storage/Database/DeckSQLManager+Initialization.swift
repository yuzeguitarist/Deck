// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import os.lock
@preconcurrency import SQLite
import SQLite3

extension DeckSQLManager {
    nonisolated func setup() {
        initializeDatabase()
    }
    
    @discardableResult
    func reinitialize(forceIntegrityCheck: Bool = false) -> Bool {
        stopSecurityScopedAccess()
        let pendingResume = embeddingBackfillPauseLock.withLock { state -> Task<Void, Never>? in
            state.pendingResume = false
            let task = state.resumeTask
            state.resumeTask = nil
            return task
        }
        pendingResume?.cancel()
        Self.initLock.lock()
        Self.isInitialized = false
        lastInitFailureAt = nil
        Self.initLock.unlock()
        closeReadOnlyDatabase()
        syncOnDBQueue {
            finalizeCachedStatements()
            db = nil
            table = nil
            dbPathLock.lock()
            currentDBPath = nil
            lastDBFileCheckAt = 0
            lastDBFileCheckResult = true
            dbPathLock.unlock()
            vecReadyDimensions.removeAll()
            vecMissingDimensionLogged.removeAll()
            vecBrokenDimensions.removeAll()
            vecBrokenDimensionLogged.removeAll()
            vecActiveTableNames.removeAll()
            vecRecoveryInProgressDimensions.removeAll()
            vecCleanupDeferredTables.removeAll()
            vecRecoverySequence = 0
            vecIndexEnabled = false
            vecLegacyTableCleaned = false
            ftsUsesTrigram = false
            publishSearchTopologySnapshot()
        }
        initializeDatabase(forceIntegrityCheck: forceIntegrityCheck)
        return Self.initLock.withLock { Self.isInitialized }
    }
    
    /// Initializes the database (thread-safe; safe to call repeatedly; `initLock` ensures it runs once).
    /// Flow: check `isInitialized`, resolve storage path, create directory, restore from backup if needed, open connection,
    /// integrity check (restore from backup on failure), register REGEXP, create tables, apply schema migrations,
    /// start background tasks (FTS trigram, backup, backfill).
    private nonisolated func initializeDatabase(forceIntegrityCheck: Bool = false) {
        Self.initLock.lock()
        defer { Self.initLock.unlock() }

        if let lastFailure = lastInitFailureAt,
           Date().timeIntervalSince(lastFailure) < initRetryBackoff {
            return
        }

        guard !Self.isInitialized else { return }
        
        let basePath = getStoragePath()
        let paths = databasePaths(for: basePath)
        let dbPath = paths.dbPath
        let backupPath = paths.backupPath
        let backupEnabled = DeckUserDefaults.databaseAutoBackupEnabled
        
        var isDir = ObjCBool(false)
        if !FileManager.default.fileExists(atPath: basePath, isDirectory: &isDir) || !isDir.boolValue {
            do {
                try FileManager.default.createDirectory(atPath: basePath, withIntermediateDirectories: true)
            } catch {
                lastInitFailureAt = Date()
                log.error("Failed to create database directory: \(error.localizedDescription)")
                return
            }
        }

        guard prepareRecoveryStorageForStartup(dbPath: dbPath) else {
            lastInitFailureAt = Date()
            log.error("Database startup paused to preserve an interrupted recovery")
            return
        }
        if !backupEnabled {
            removeRecoveryBackupFiles(at: backupPath)
        }
        
        var restoredFromBackupAtStartup = false
        if backupEnabled,
            !FileManager.default.fileExists(atPath: dbPath) &&
            FileManager.default.fileExists(atPath: backupPath) {
            let currentBlobs = URL(fileURLWithPath: blobsDirectoryPath(for: basePath), isDirectory: true)
            guard restoreDatabaseFromBackup(
                dbPath: dbPath, backupPath: backupPath, preserveDamagedCopy: directoryExists(at: currentBlobs)
            ) else {
                lastInitFailureAt = Date()
                return
            }
            restoredFromBackupAtStartup = true
            log.info("Restored database from backup at startup")
        }

        do {
            let startupResult: (semanticBackfillDB: Connection?, deferredIntegrityDB: Connection?) = try syncOnDBQueue {
                try openDatabase(at: dbPath)

                let runSyncIntegrity = restoredFromBackupAtStartup
                    || forceIntegrityCheck
                    || !probeDatabaseHeaderAndSchema()
                var deferredIntegrityDB: Connection? = nil
                var integrityOK = true
                if runSyncIntegrity {
                    integrityOK = performIntegrityCheckIfNeeded(force: true)
                } else if shouldRunPeriodicIntegrityCheck() {
                    deferredIntegrityDB = db
                }
                if !integrityOK {
                    log.warn("Database integrity check failed, attempting to restore from backup")
                    closeReadOnlyDatabase()
                    db = nil
                    publishSearchTopologySnapshot()
                    if backupEnabled {
                        if restoreDatabaseFromBackup(dbPath: dbPath, backupPath: backupPath, preserveDamagedCopy: true) {
                            restoredFromBackupAtStartup = true
                            try openDatabase(at: dbPath)
                            integrityOK = performIntegrityCheckIfNeeded(force: true)
                            if !integrityOK {
                                handleDBError(NSError(domain: "DeckSQL", code: -2, userInfo: [
                                    NSLocalizedDescriptionKey: "Database integrity check failed after restore"
                                ]))
                                closeReadOnlyDatabase()
                                db = nil
                                publishSearchTopologySnapshot()
                                throw NSError(domain: "DeckSQL", code: -2, userInfo: [
                                    NSLocalizedDescriptionKey: "Database integrity check failed after restore"
                                ])
                            }
                        } else {
                            handleDBError(NSError(domain: "DeckSQL", code: -3, userInfo: [
                                NSLocalizedDescriptionKey: "Database integrity check failed and no backup available"
                            ]))
                            throw NSError(domain: "DeckSQL", code: -3, userInfo: [
                                NSLocalizedDescriptionKey: "Database integrity check failed and no backup available"
                            ])
                        }
                    } else {
                        handleDBError(NSError(domain: "DeckSQL", code: -4, userInfo: [
                            NSLocalizedDescriptionKey: "Database integrity check failed and automatic backups are disabled"
                        ]))
                        closeReadOnlyDatabase()
                        db = nil
                        publishSearchTopologySnapshot()
                        throw NSError(domain: "DeckSQL", code: -4, userInfo: [
                            NSLocalizedDescriptionKey: "Database integrity check failed and automatic backups are disabled"
                        ])
                    }
                }

                guard registerCustomFunctions() else {
                    log.error("registerCustomFunctions failed; database not fully initialized")
                    closeReadOnlyDatabase()
                    db = nil
                    table = nil
                    publishSearchTopologySnapshot()
                    throw NSError(domain: "DeckSQL", code: -5, userInfo: [
                        NSLocalizedDescriptionKey: "Failed to register custom SQL functions"
                    ])
                }
                guard createTable() else {
                    log.error("createTable failed; database not fully initialized")
                    closeReadOnlyDatabase()
                    db = nil
                    table = nil
                    publishSearchTopologySnapshot()
                    throw NSError(domain: "DeckSQL", code: -6, userInfo: [
                        NSLocalizedDescriptionKey: "Failed to create database tables"
                    ])
                }
                let migration = applyMigrations()
                guard migration.healthy else {
                    log.error("applyMigrations reported unhealthy state; database not fully initialized")
                    closeReadOnlyDatabase()
                    db = nil
                    table = nil
                    publishSearchTopologySnapshot()
                    throw NSError(domain: "DeckSQL", code: -7, userInfo: [
                        NSLocalizedDescriptionKey: "Database migrations did not complete in a healthy state"
                    ])
                }

                openReadOnlyDatabase(at: dbPath)
                scheduleVecIndexBackfillIfNeeded()
                publishSearchTopologySnapshot()

                log.info("Database initialized at: \(dbPath)")
                if runSyncIntegrity {
                    // Synchronous integrity checks fault the writer map. Drop those
                    // pages once, then put the 128MB ceiling back.
                    _ = try? db?.run("PRAGMA mmap_size = 0")
                    _ = try? db?.run("PRAGMA mmap_size = 134217728")
                }
                if let handle = db?.handle {
                    _ = sqlite3_db_release_memory(handle)
                }
                _ = try? db?.run("PRAGMA shrink_memory")
                Self.isInitialized = true
                lastInitFailureAt = nil
                return (migration.startsImageMigration ? nil : db, deferredIntegrityDB)
            }

            if let deferredIntegrityDB = startupResult.deferredIntegrityDB {
                scheduleDeferredStartupIntegrityCheck(for: deferredIntegrityDB)
            }
            let semanticBackfillDB = startupResult.semanticBackfillDB

            scheduleReadPathMetadataBackfillIfNeeded()
            let storageDirForCleanup = basePath
            Task.detached(priority: .utility) {
                LANReceivedCleanup.cleanupStaleStagingDirectories(storagePath: storageDirForCleanup)
                LANReceivedCleanup.cleanupExpiredDirectories(storagePath: storageDirForCleanup)
                await DeckSQLManager.shared.sweepReceivedFiles()
            }
            Task { @MainActor in
                DeckSQLManager.shared.backfillFileSearchTextIfNeeded()
                DeckSQLManager.shared.ensureFTSTrigramIfAvailable()
            }
            if backupEnabled {
                let refreshProtectedBackup = restoredFromBackupAtStartup && DeckUserDefaults.securityModeEnabled
                Task {
                    DeckSQLManager.shared.backupDatabaseIfNeeded(dbPath: dbPath, backupPath: backupPath, force: refreshProtectedBackup)
                }
            }
            if let semanticBackfillDB {
                // Checking a fully indexed history scans the whole table. Schedule it
                // after the synchronous initialization work has left the writer queue.
                let expectedConnection = WeakWriterConnection(semanticBackfillDB)
                dbBackgroundQueue.async(qos: .utility, flags: .enforceQoS) { [weak self] in
                    guard let self, let connection = expectedConnection.value, self.db === connection else { return }
                    self.scheduleSemanticEmbeddingBackfillIfNeeded()
                }
            }
        } catch {
            lastInitFailureAt = Date()
            log.error("Database connection error: \(error.localizedDescription)")
        }
    }
    
    nonisolated func getStoragePath() -> String {
        #if DEBUG
        if let root = MemOptIsolation.storageRoot {
            stopSecurityScopedAccess()
            return (root as NSString).appendingPathComponent("Deck")
        }
        #endif

        var basePath: String

        if DeckUserDefaults.useCustomStorage {
            if let bookmarkData = DeckUserDefaults.storageBookmark {
                basePath = resolveSecurityScopedStoragePath(from: bookmarkData)
                    ?? DeckUserDefaults.customStoragePath
                    ?? defaultStoragePath()
            } else if let customPath = DeckUserDefaults.customStoragePath {
                stopSecurityScopedAccess()
                basePath = customPath
            } else {
                stopSecurityScopedAccess()
                basePath = defaultStoragePath()
            }
        } else {
            stopSecurityScopedAccess()
            basePath = defaultStoragePath()
        }

        return (basePath as NSString).appendingPathComponent("Deck")
    }

    private nonisolated func resolveSecurityScopedStoragePath(from bookmarkData: Data) -> String? {
        var isStale = false
        do {
            let url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )

            let result = ensureSecurityScopedAccess(for: url)
            if result.success {
                if result.didStart {
                    log.debug("Restored security-scoped access to \(url.path)")
                }
                if isStale {
                    if let newBookmark = try? url.bookmarkData(
                        options: .withSecurityScope,
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    ) {
                        DeckUserDefaults.storageBookmark = newBookmark
                        log.debug("Refreshed stale bookmark")
                    }
                }
                return url.path
            }
            log.error("Failed to start security-scoped access for \(url.path)")
        } catch {
            log.error("Failed to resolve bookmark: \(error)")
        }

        stopSecurityScopedAccess()
        return nil
    }

    private nonisolated func ensureSecurityScopedAccess(for url: URL) -> (success: Bool, didStart: Bool) {
        securityScopeLock.lock()
        defer { securityScopeLock.unlock() }

        if let currentURL = securityScopedURL,
           securityScopedAccessActive,
           currentURL.path == url.path {
            return (true, false)
        }

        if securityScopedAccessActive {
            securityScopedURL?.stopAccessingSecurityScopedResource()
            securityScopedAccessActive = false
            securityScopedURL = nil
        }

        guard url.startAccessingSecurityScopedResource() else {
            securityScopedURL = nil
            securityScopedAccessActive = false
            return (false, false)
        }

        securityScopedURL = url
        securityScopedAccessActive = true
        return (true, true)
    }

    nonisolated func stopSecurityScopedAccess() {
        securityScopeLock.lock()
        defer { securityScopeLock.unlock() }

        guard securityScopedAccessActive else {
            securityScopedURL = nil
            return
        }

        securityScopedURL?.stopAccessingSecurityScopedResource()
        securityScopedURL = nil
        securityScopedAccessActive = false
    }
    
    private nonisolated func defaultStoragePath() -> String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path
            ?? (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support")
    }
    
    nonisolated func getStorageDirectory() -> String {
        getStoragePath()
    }

    nonisolated func databasePaths(for basePath: String) -> (dbPath: String, backupPath: String) {
        let dbPath = (basePath as NSString).appendingPathComponent("Deck.sqlite3")
        let backupPath = (basePath as NSString).appendingPathComponent(backupFileName)
        return (dbPath, backupPath)
    }

    nonisolated func blobsDirectoryPath(for basePath: String) -> String {
        (basePath as NSString).appendingPathComponent("Blobs")
    }

    nonisolated func recoveryBlobsBackupPath(for backupPath: String) -> String {
        backupPath + ".blobs"
    }

    nonisolated func directoryExists(at url: URL) -> Bool {
        var isDirectory = ObjCBool(false)
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    nonisolated func referencedBlobState(in db: Connection) -> (hasReferences: Bool, firstMissingPath: String?) {
        do {
            let stmt = try db.prepare("""
                SELECT blob_path
                FROM ClipboardHistory
                WHERE blob_path IS NOT NULL
                  AND blob_path != ''
                """)
            var hasReferences = false
            while let row = try stmt.failableNext() {
                guard let path = row[0] as? String, !path.isEmpty else { continue }
                hasReferences = true
                if !FileManager.default.fileExists(atPath: path) {
                    return (true, path)
                }
            }
            return (hasReferences, nil)
        } catch {
            log.debug("Failed to inspect referenced blob files before backup: \(error.localizedDescription)")
        }
        return (false, nil)
    }

    @discardableResult
    nonisolated func clearMissingBlobReferences(reason: String) -> Int {
        let cleared = withDB {
            guard let db = self.db, let table = self.table else { return 0 }
            let rows = Array(try db.prepare(
                table
                    .select(Col.id, Col.blobPath)
                    .filter(Col.blobPath != nil)
                    .order(Col.id.asc)
            ))
            var cleared = 0
            for row in rows {
                let id = try row.get(Col.id)
                guard let path = try row.get(Col.blobPath), !path.isEmpty else { continue }
                guard !FileManager.default.fileExists(atPath: path) else { continue }
                let query = table.filter(Col.id == id)
                try db.run(query.update(Col.blobPath <- nil))
                cleared += 1
            }
            return cleared
        } ?? 0

        if cleared > 0 {
            log.warn("Cleared \(cleared) missing blob references after \(reason)")
        }
        return cleared
    }

    nonisolated func commitStagedDatabaseAndBlobSnapshot(
        databaseURL: URL,
        stagedDatabaseURL: URL,
        blobsURL: URL,
        stagedBlobsURL: URL?,
        removeExistingBlobsIfNoStage: Bool,
        preserveReplacedIn preservationURL: URL? = nil
    ) throws {
        try StorageSecurityHelpers.commitStagedDatabaseAndBlobSnapshot(
            databaseURL: databaseURL,
            stagedDatabaseURL: stagedDatabaseURL,
            blobsURL: blobsURL,
            stagedBlobsURL: stagedBlobsURL,
            removeExistingBlobsIfNoStage: removeExistingBlobsIfNoStage,
            preserveReplacedIn: preservationURL
        )
    }

    nonisolated func configureSQLiteConnection(_ connection: Connection, role: String, readOnly: Bool) {
        connection.busyTimeout = 5.0

        // Disable lookaside buffers on read-only connections and keep the writer's lookaside
        // compact (8 KiB instead of SQLite's ~120 KiB default) to reduce idle dirty heap.
        _ = deck_sqlite_configure_lookaside(connection.handle, readOnly ? 0 : 128, readOnly ? 0 : 64)

        // Use a modest mmap size to reduce read overhead without inflating heap usage.
        do {
            try connection.run("PRAGMA mmap_size = 134217728") // 128MB
        } catch {
            log.debug("Failed to set mmap_size for \(role): \(error.localizedDescription)")
        }

        do {
            try connection.run("PRAGMA temp_store = MEMORY")
        } catch {
            log.debug("Failed to set temp_store MEMORY for \(role): \(error.localizedDescription)")
        }

        // Keep page caches bounded so hot B-tree pages stay warm via mmap without pinning
        // tens of megabytes of dirty SQLite pager memory while idle.
        let cacheKB = readOnly ? Self.readerCacheSizeKB : Self.writerCacheSizeKB
        do {
            try connection.run("PRAGMA cache_size = -\(cacheKB)")
        } catch {
            log.debug("Failed to set cache_size for \(role): \(error.localizedDescription)")
        }

        if readOnly {
            do {
                try connection.run("PRAGMA query_only = ON")
            } catch {
                log.debug("Failed to set query_only for \(role): \(error.localizedDescription)")
            }
            return
        }

        // High-impact writer pragmas for a clipboard-history workload:
        // - WAL: readers don't block writers; fewer "database is locked" stalls under frequent inserts.
        // - synchronous NORMAL: good durability/perf tradeoff for WAL on desktop.
        // - wal_autocheckpoint: cap WAL growth to keep checkpoint cost bounded.
        do { _ = try connection.scalar("PRAGMA journal_mode = WAL") } catch { log.debug("Failed to set journal_mode WAL for \(role): \(error.localizedDescription)") }
        do { _ = try connection.scalar("PRAGMA synchronous = NORMAL") } catch { log.debug("Failed to set synchronous NORMAL for \(role): \(error.localizedDescription)") }
        do { _ = try connection.scalar("PRAGMA wal_autocheckpoint = 1000") } catch { log.debug("Failed to set wal_autocheckpoint for \(role): \(error.localizedDescription)") }
        do { _ = try connection.scalar("PRAGMA journal_size_limit = 16777216") } catch { log.debug("Failed to set journal_size_limit for \(role): \(error.localizedDescription)") }
    }

    private nonisolated func openReadOnlyDatabase(at dbPath: String) {
        syncOnDBReadQueue {
            finalizeReaderCachedStatements()
            readerDb = nil
            completedLiteralSearch = nil
            readerPresentationCount = nil
            readerDistinctApps = nil
            dbPathLock.withLock { snapshotSearchGeneration = nil }
            do {
                let readConnection = try Connection(dbPath, readonly: true)
                configureSQLiteConnection(readConnection, role: "reader", readOnly: true)
                installSearchFunctions(on: readConnection, role: "reader")
                readerDb = readConnection
                dbPathLock.withLock { snapshotSearchGeneration = UUID() }
                log.debug("Read-only SQLite connection opened")
            } catch {
                readerDb = nil
                log.warn("Read-only SQLite connection unavailable; falling back to writer: \(error.localizedDescription)")
            }
        }
    }

    nonisolated func closeReadOnlyDatabase() {
        dbPathLock.withLock {
            snapshotSearchGeneration = nil
            storageGeneration &+= 1
        }
        encryptedSearchCache.invalidate(revokingScope: true)
        syncOnDBReadQueue {
            finalizeReaderCachedStatements()
            readerDb = nil
            completedLiteralSearch = nil
            readerPresentationCount = nil
            readerDistinctApps = nil
        }
        // Backup recovery may replace the SQLite file immediately after this.
        // The vector lane only reads and never waits on the writer or reader queues.
        dbQueues.vectorReader.sync { vectorReader = nil }
    }

    private nonisolated func openDatabase(at dbPath: String) throws {
        closeReadOnlyDatabase()
        pendingUniqueIdBackfill.removeAll(keepingCapacity: true)
        vecIndexEnabled = false
        vecReadyDimensions.removeAll()
        vecLegacyTableCleaned = false
        vecMissingDimensionLogged.removeAll()
        vecBrokenDimensions.removeAll()
        vecBrokenDimensionLogged.removeAll()
        vecRecoveryInProgressDimensions.removeAll()
        vecCleanupDeferredTables.removeAll()
        vecRecoverySequence = 0
        loadPersistedVecActiveTables()
        db = try Connection(dbPath)
        // Cache the opened db path so validity checks don't resolve security-scoped bookmarks on every query.
        dbPathLock.lock()
        currentDBPath = dbPath
        lastDBFileCheckAt = 0
        lastDBFileCheckResult = true
        dbPathLock.unlock()
        if let db = db {
            configureSQLiteConnection(db, role: "writer", readOnly: false)
        }
        initializeSQLiteVecOnConnection()
        loadSQLiteVecExtensionIfAvailable()
        dropVectorTriggersIfModuleMissing()
        publishSearchTopologySnapshot()
    }
}
