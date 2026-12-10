// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension StorageSettingsView {
    // MARK: - One-click maintenance (organize / self-check / rollback)

    func startMaintenance() {
        guard !isMaintenanceRunning else { return }
        isMaintenanceRunning = true
        UnfinishedWork.begin()

        Task {
            defer { UnfinishedWork.end() }
            let report = await StorageMaintenanceService.shared.runMaintenance(retentionDays: DeckUserDefaults.historyRetentionDays)
            await MainActor.run {
                isMaintenanceRunning = false
                maintenanceReport = report
            }
            await loadActiveMaintenanceSnapshot()
            refreshStorageInfo()
        }
    }

    func undoMaintenance() {
        guard !isMaintenanceRunning else { return }
        isMaintenanceRunning = true
        UnfinishedWork.begin()

        Task {
            defer { UnfinishedWork.end() }
            let report = await StorageMaintenanceService.shared.rollbackLastMaintenance()
            await MainActor.run {
                isMaintenanceRunning = false
                maintenanceReport = report
            }
            await loadActiveMaintenanceSnapshot()
            refreshStorageInfo()
        }
    }

    func loadActiveMaintenanceSnapshot() async {
        let snapshot = await StorageMaintenanceService.shared.activeSnapshot()
        await MainActor.run {
            activeMaintenanceSnapshot = snapshot
            scheduleMaintenanceSnapshotExpiryUI(snapshot)
        }
    }

    func scheduleMaintenanceSnapshotExpiryUI(_ snapshot: StorageMaintenanceService.SnapshotMetadata?) {
        maintenanceSnapshotExpiryTask?.cancel()
        guard let snapshot else { return }

        let delay = snapshot.expiresAt.timeIntervalSinceNow
        guard delay > 0 else {
            activeMaintenanceSnapshot = nil
            return
        }

        maintenanceSnapshotExpiryTask = Task {
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                return
            }
            if Task.isCancelled { return }
            await MainActor.run {
                activeMaintenanceSnapshot = nil
            }
        }
    }

    func snapshotExpirySubtitle(_ snapshot: StorageMaintenanceService.SnapshotMetadata) -> String {
        let timeString = formatSnapshotExpiry(snapshot.expiresAt)
        return String(format: NSLocalizedString("将于 %@ 自动失效", comment: "Snapshot expiry subtitle"), timeString)
    }

    func formatSnapshotExpiry(_ date: Date) -> String {
        // macOS 12+ has .formatted, keep a consistent formatter here.
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
    
    func refreshStorageInfo(force: Bool = false) {
        refreshRecoveryBackupAvailability()
        let now = ProcessInfo.processInfo.systemUptime
        if !force,
           now - lastStorageRefreshUptime < storageRefreshMinInterval,
           storageInfoTask != nil {
            return
        }
        lastStorageRefreshUptime = now

        let path = currentStoragePath
        storageInfoTask?.cancel()
        storageInfoTask = Task {
            async let count = DeckSQLManager.shared.count()
            let size = await Self.calculateStorageSizeOffMain(path: path)
            guard !Task.isCancelled else { return }
            itemCount = await count
            storageSize = size
        }
    }

    nonisolated static func calculateStorageSizeOffMain(path: String) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let fileManager = FileManager.default
                guard fileManager.fileExists(atPath: path) else {
                    continuation.resume(returning: "0 KB")
                    return
                }

                var totalSize: Int64 = 0
                if let enumerator = fileManager.enumerator(atPath: path) {
                    while let file = enumerator.nextObject() as? String {
                        let filePath = (path as NSString).appendingPathComponent(file)
                        if let attrs = try? fileManager.attributesOfItem(atPath: filePath),
                           let size = attrs[.size] as? Int64 {
                            totalSize += size
                        }
                    }
                }

                continuation.resume(returning: formatBytes(totalSize))
            }
        }
    }

    nonisolated static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    func refreshRecoveryBackupAvailability() {
        let backupPath = DeckSQLManager.shared.getDatabaseRecoveryBackupPath()
        recoveryBackupFileExists = FileManager.default.fileExists(atPath: backupPath)
    }

    func restoreDatabaseFromRecoveryBackupNow() {
        guard canRestoreDatabaseFromRecoveryBackup else {
            refreshRecoveryBackupAvailability()
            return
        }

        let alert = NSAlert()
        alert.messageText = NSLocalizedString("从备份恢复数据库？", comment: "Restore recovery backup confirmation title")
        alert.informativeText = NSLocalizedString("当前数据库将被替换。此操作无法撤销。", comment: "Restore recovery backup confirmation message")
        alert.alertStyle = .warning
        alert.addButton(withTitle: NSLocalizedString("确定", comment: "OK"))
        alert.addButton(withTitle: NSLocalizedString("取消", comment: "Cancel"))

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let restored = DeckSQLManager.shared.restoreDatabaseRecoveryBackupNow()
        Task {
            if restored, DeckUserDefaults.securityModeEnabled {
                // Restoring an older/plaintext recovery backup while security mode is already
                // enabled must not leave mixed plaintext rows behind.
                let encrypted = await DeckDataStore.shared.resaveWithCurrentEncryption(encrypt: true)
                if !encrypted {
                    await DeckDataStore.shared.loadInitialData()
                }
            } else {
                await DeckDataStore.shared.loadInitialData()
            }
        }
        refreshRecoveryBackupAvailability()
        refreshStorageInfo(force: true)
    }
    
    func switchBackToDefaultStorage() {
        let oldStoragePath = DeckDataStore.shared.getStoragePath()
        let defaultPath = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path
            ?? NSHomeDirectory()
        let newStoragePath = (defaultPath as NSString).appendingPathComponent("Deck")
        do {
            try migrateDatabase(from: oldStoragePath, to: newStoragePath, forceOverwrite: true)
            applyStorageSelection(useCustomStorage: false, customPath: nil, bookmark: nil)
            DeckDataStore.shared.reinitializeStorage()
            refreshStorageInfo(force: true)
        } catch {
            useCustomStorage = true
            showStorageMigrationError(error)
        }
    }

    func openStorageFolder() {
        let path = currentStoragePath
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path)
    }
    
    func selectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = NSLocalizedString("选择", comment: "Select button")

        if panel.runModal() == .OK, let url = panel.url {
            let oldStoragePath = DeckDataStore.shared.getStoragePath()
            let previousUseCustomStorage = DeckUserDefaults.useCustomStorage
            let previousCustomPath = DeckUserDefaults.customStoragePath
            let previousBookmark = DeckUserDefaults.storageBookmark

            do {
                let bookmarkData = try url.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )

                try beginScopedAccess(to: url)
                defer { url.stopAccessingSecurityScopedResource() }

                let newBasePath = (url.path as NSString).appendingPathComponent("Deck")

                try migrateDatabase(from: oldStoragePath, to: newBasePath)

                applyStorageSelection(useCustomStorage: true, customPath: url.path, bookmark: bookmarkData)
                DeckDataStore.shared.reinitializeStorage()
                refreshStorageInfo(force: true)
            } catch {
                applyStorageSelection(
                    useCustomStorage: previousUseCustomStorage,
                    customPath: previousCustomPath,
                    bookmark: previousBookmark
                )
                log.error("Failed to switch storage folder: \(error)")
                showStorageMigrationError(error)
            }
        }
    }

    /// Migrates the database files.
    /// - Parameter forceOverwrite: overwrite an existing target (used when switching back from external storage)
    func migrateDatabase(from oldPath: String, to newPath: String, forceOverwrite: Bool = false) throws {
        let fm = FileManager.default

        if !fm.fileExists(atPath: newPath) {
            do {
                try fm.createDirectory(atPath: newPath, withIntermediateDirectories: true)
            } catch {
                throw StorageMigrationError.createDirectoryFailed(error)
            }
        }

        let oldDBPath = (oldPath as NSString).appendingPathComponent("Deck.sqlite3")
        let newDBPath = (newPath as NSString).appendingPathComponent("Deck.sqlite3")
        let oldWalPath = oldDBPath + "-wal"

        guard fm.fileExists(atPath: oldDBPath) else {
            throw StorageMigrationError.sourceDatabaseMissing(oldDBPath)
        }

        let needsMigration: Bool
        if !fm.fileExists(atPath: newDBPath) {
            needsMigration = true
        } else if forceOverwrite {
            // Force overwrite: compare modification times, including the WAL file timestamp
            let oldAttrs = try? fm.attributesOfItem(atPath: oldDBPath)
            let oldWalAttrs = try? fm.attributesOfItem(atPath: oldWalPath)
            let newAttrs = try? fm.attributesOfItem(atPath: newDBPath)
            let oldDate = oldAttrs?[.modificationDate] as? Date ?? Date.distantPast
            let oldWalDate = oldWalAttrs?[.modificationDate] as? Date ?? Date.distantPast
            let newDate = newAttrs?[.modificationDate] as? Date ?? Date.distantPast
            // Use the newer of the source DB and WAL
            let latestOldDate = max(oldDate, oldWalDate)
            needsMigration = latestOldDate > newDate
            if needsMigration {
                log.info("Source database is newer (db: \(oldDate), wal: \(oldWalDate)), will overwrite destination")
            }
        } else {
            needsMigration = false
        }

        guard needsMigration else {
            log.info("No migration needed - destination already exists or is up to date")
            return
        }
        let source = URL(fileURLWithPath: oldPath, isDirectory: true)
        let destination = URL(fileURLWithPath: newPath, isDirectory: true)
        guard source.resolvingSymlinksInPath().standardizedFileURL != destination.resolvingSymlinksInPath().standardizedFileURL else {
            return
        }
        guard let sourceLease = BlobStorage.LifecycleLease.acquire(in: source, operation: LOCK_EX | LOCK_NB),
              let destinationLease = BlobStorage.LifecycleLease.acquire(in: destination, operation: LOCK_EX | LOCK_NB) else {
            throw StorageMigrationError.migrationFailed(CocoaError(.fileLocking))
        }
        defer { withExtendedLifetime((sourceLease, destinationLease)) {} }

        // Run a WAL checkpoint before copying so all transactions are on disk
        if fm.fileExists(atPath: oldWalPath) {
            let checkpointOK = DeckSQLManager.checkpointWAL(at: oldDBPath)
            guard checkpointOK else {
                throw StorageMigrationError.walCheckpointFailed
            }
        }

        // Remember every moved file/folder immediately so partial move failures restore cleanly without deleting live sidecars (S06).
        let backupSuffix = ".backup-\(UUID().uuidString)"
        let backupPath = newDBPath + backupSuffix
        let walBackupPath = newDBPath + "-wal" + backupSuffix
        let shmBackupPath = newDBPath + "-shm" + backupSuffix
        var backedUpFiles: [(original: String, backup: String)] = []
        var copiedMainDB = false
        var backedUpFolders: [(original: String, backup: String)] = []
        var copiedFolders: [String] = []

        do {
            // If the target exists, back up the main DB and any sidecars, recording each move immediately.
            if fm.fileExists(atPath: newDBPath) {
                try? fm.removeItem(atPath: backupPath)
                try fm.moveItem(atPath: newDBPath, toPath: backupPath)
                backedUpFiles.append((original: newDBPath, backup: backupPath))
                try? fm.removeItem(atPath: walBackupPath)
                try? fm.removeItem(atPath: shmBackupPath)
                if fm.fileExists(atPath: newDBPath + "-wal") {
                    try fm.moveItem(atPath: newDBPath + "-wal", toPath: walBackupPath)
                    backedUpFiles.append((original: newDBPath + "-wal", backup: walBackupPath))
                }
                if fm.fileExists(atPath: newDBPath + "-shm") {
                    try fm.moveItem(atPath: newDBPath + "-shm", toPath: shmBackupPath)
                    backedUpFiles.append((original: newDBPath + "-shm", backup: shmBackupPath))
                }
                log.info("Existing database backed up")
            }

            try fm.copyItem(atPath: oldDBPath, toPath: newDBPath)
            copiedMainDB = true
            log.info("Database migrated from \(oldDBPath) to \(newDBPath)")

            let oldBlobsPath = (oldPath as NSString).appendingPathComponent("Blobs")
            let newBlobsPath = (newPath as NSString).appendingPathComponent("Blobs")
            if fm.fileExists(atPath: oldBlobsPath) {
                if fm.fileExists(atPath: newBlobsPath) {
                    let blobsBackupPath = newBlobsPath + backupSuffix
                    try fm.moveItem(atPath: newBlobsPath, toPath: blobsBackupPath)
                    backedUpFolders.append((original: newBlobsPath, backup: blobsBackupPath))
                }
                try fm.copyItem(atPath: oldBlobsPath, toPath: newBlobsPath)
                copiedFolders.append(newBlobsPath)
                log.info("Blobs folder migrated")

                guard DeckSQLManager.updateBlobPaths(
                    inDatabaseAt: newDBPath,
                    oldBlobsPath: oldBlobsPath,
                    newBlobsPath: newBlobsPath
                ) else {
                    throw NSError(domain: "DeckStorageMigration", code: -1, userInfo: [
                        NSLocalizedDescriptionKey: "Failed to update blob paths in migrated database"
                    ])
                }
            }

            // Files from other devices, which clips name by their paths.
            for folder in ReceivedFiles.folderNames {
                let oldFolder = (oldPath as NSString).appendingPathComponent(folder)
                let newFolder = (newPath as NSString).appendingPathComponent(folder)
                guard fm.fileExists(atPath: oldFolder) else { continue }
                if fm.fileExists(atPath: newFolder) {
                    let folderBackupPath = newFolder + backupSuffix
                    try fm.moveItem(atPath: newFolder, toPath: folderBackupPath)
                    backedUpFolders.append((original: newFolder, backup: folderBackupPath))
                }
                try fm.copyItem(atPath: oldFolder, toPath: newFolder)
                copiedFolders.append(newFolder)
            }
            guard DeckSQLManager.moveReceivedPaths(inDatabaseAt: newDBPath, from: oldPath, to: newPath) else {
                throw NSError(domain: "DeckStorageMigration", code: -2, userInfo: [
                    NSLocalizedDescriptionKey: "Failed to update received file paths in migrated database"
                ])
            }

            for entry in backedUpFiles {
                try? fm.removeItem(atPath: entry.backup)
            }
            for entry in backedUpFolders {
                try? fm.removeItem(atPath: entry.backup)
            }
            Task(priority: .utility) {
                await StorageMaintenanceService.shared.invalidateActiveSnapshot()
            }

            // Note: the original database is not deleted; the user removes it manually after testing
            log.info("Original database preserved at: \(oldDBPath)")

        } catch {
            log.error("Failed to migrate database: \(error)")

            for copied in copiedFolders {
                try? fm.removeItem(atPath: copied)
            }
            for entry in backedUpFolders.reversed() {
                if fm.fileExists(atPath: entry.original) {
                    try? fm.removeItem(atPath: entry.original)
                }
                if fm.fileExists(atPath: entry.backup) {
                    try? fm.moveItem(atPath: entry.backup, toPath: entry.original)
                }
            }

            // Remove only newly created DB artifacts before restoring any original files moved to backups.
            if copiedMainDB {
                try? fm.removeItem(atPath: newDBPath)
                if backedUpFiles.contains(where: { $0.original == newDBPath + "-wal" }) {
                    try? fm.removeItem(atPath: newDBPath + "-wal")
                }
                if backedUpFiles.contains(where: { $0.original == newDBPath + "-shm" }) {
                    try? fm.removeItem(atPath: newDBPath + "-shm")
                }
            }
            if !backedUpFiles.isEmpty {
                log.info("Restoring database files from backup...")
                for entry in backedUpFiles.reversed() {
                    if fm.fileExists(atPath: entry.original) {
                        try? fm.removeItem(atPath: entry.original)
                    }
                    if fm.fileExists(atPath: entry.backup) {
                        try? fm.moveItem(atPath: entry.backup, toPath: entry.original)
                    }
                }
                log.info("Database files restored from backup")
            }

            throw StorageMigrationError.migrationFailed(error)
        }
    }
    
    func clearAllData() {
        // Require authentication if security mode is enabled
        if isSecurityEnabled {
            Task {
                let authenticated = await SecurityService.shared.authenticate(reason: NSLocalizedString("验证身份以清除数据", comment: "Authenticate to clear data"))
                
                await MainActor.run {
                    if authenticated {
                        performClearAllData()
                    }
                }
            }
        } else {
            performClearAllData()
        }
    }
    
    func performClearAllData() {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("清除所有数据？", comment: "Clear data confirmation title")
        alert.informativeText = CloudSyncService.shared.isOn
            ? NSLocalizedString("所有剪贴板历史都将从此 Mac 和与其同步的设备中删除。此操作无法撤销。", comment: "Clear data confirmation message with sync")
            : NSLocalizedString("所有剪贴板历史都将删除。此操作无法撤销。", comment: "Clear data confirmation message")
        alert.alertStyle = .warning
        alert.addButton(withTitle: NSLocalizedString("清除", comment: "Clear"))
        alert.addButton(withTitle: NSLocalizedString("取消", comment: "Cancel"))
        
        if alert.runModal() == .alertFirstButtonReturn {
            DeckDataStore.shared.clearAllData {
                refreshStorageInfo()
            }
        }
    }
}
