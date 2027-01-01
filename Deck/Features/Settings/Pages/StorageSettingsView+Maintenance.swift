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

        Task {
            // An encrypted backup is only restored with its key.
            if DeckUserDefaults.securityModeEnabled { _ = await SecurityService.requestKey() }
            let restored = DeckSQLManager.shared.restoreDatabaseRecoveryBackupNow()
            if restored, DeckUserDefaults.securityModeEnabled {
                DeckSQLManager.shared.createDatabaseRecoveryBackupNow()
                await DeckDataStore.shared.encryptionChanged?()
            }
            await DeckDataStore.shared.loadInitialData()
            refreshRecoveryBackupAvailability()
            refreshStorageInfo(force: true)
        }
    }
    
    func openStorageFolder() {
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: currentStoragePath)
    }

    func selectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = NSLocalizedString("选择", comment: "Select button")

        guard panel.runModal() == .OK, let url = panel.url else {
            useCustomStorage = DeckUserDefaults.useCustomStorage
            return
        }
        switchStorage(to: url)
    }

    private static func confirmOpeningHistory() -> Bool {
        let alert = NSAlert()
        alert.messageText = StorageMigrationError.existingHistory.localizedDescription
        alert.informativeText = NSLocalizedString(
            "当前记录会保留在原位置，两份记录不会合并。若要复制当前记录，请取消并选择一个空文件夹，或先将目标位置的 Deck 文件夹移到别处。",
            comment: "Storage: how to keep or copy the current history"
        )
        alert.addButton(withTitle: NSLocalizedString("取消", comment: "Cancel"))
        alert.addButton(withTitle: NSLocalizedString("打开", comment: "Open"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    func switchStorage(to folder: URL?, confirmOpening: @MainActor () -> Bool = StorageSettingsView.confirmOpeningHistory) {
        defer { useCustomStorage = DeckUserDefaults.useCustomStorage }
        do {
            if let folder { try beginScopedAccess(to: folder) }
            defer { folder?.stopAccessingSecurityScopedResource() }
            let bookmark = try folder?.bookmarkData(
                options: .withSecurityScope,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            let destination = DeckSQLManager.shared.storagePath(in: folder?.path)
            do {
                try migrateDatabase(from: currentStoragePath, to: destination)
            } catch StorageMigrationError.existingHistory {
                guard confirmOpening() else { return }
            }

            DeckUserDefaults.customStoragePath = folder?.path
            DeckUserDefaults.storageBookmark = bookmark
            DeckUserDefaults.useCustomStorage = folder != nil
            customPath = folder?.path ?? ""
            DeckDataStore.shared.reinitializeStorage()
            refreshStorageInfo(force: true)
        } catch {
            log.error("Failed to switch storage folder: \(error)")
            showStorageMigrationError(error)
        }
    }

    /// Publishes a new history only after its database and files are ready. Existing histories are never replaced.
    func migrateDatabase(from oldPath: String, to newPath: String) throws {
        let fm = FileManager.default
        let manager = DeckSQLManager.shared
        let source = URL(fileURLWithPath: oldPath, isDirectory: true)
        let destination = URL(fileURLWithPath: newPath, isDirectory: true)
        guard source.resolvingSymlinksInPath().standardizedFileURL != destination.resolvingSymlinksInPath().standardizedFileURL else {
            return
        }

        let original = manager.databasePaths(for: oldPath).dbPath
        let target = manager.databasePaths(for: newPath)
        guard !fm.fileExists(atPath: target.dbPath) else { throw StorageMigrationError.existingHistory }
        guard fm.fileExists(atPath: original) else { throw StorageMigrationError.sourceDatabaseMissing(original) }
        do {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            throw StorageMigrationError.createDirectoryFailed(error)
        }
        guard let sourceLease = BlobStorage.LifecycleLease.acquire(in: source, operation: LOCK_EX | LOCK_NB),
              let destinationLease = BlobStorage.LifecycleLease.acquire(in: destination, operation: LOCK_EX | LOCK_NB) else {
            throw StorageMigrationError.migrationFailed(CocoaError(.fileLocking))
        }
        defer { withExtendedLifetime((sourceLease, destinationLease)) {} }

        let originalBlobs = manager.blobsDirectoryPath(for: oldPath)
        let folders = [URL(fileURLWithPath: originalBlobs).lastPathComponent] + ReceivedFiles.folderNames
        let sidecars = ["-wal", "-shm", "-journal"].map { target.dbPath + $0 }
        let backups = [target.backupPath, manager.recoveryBlobsBackupPath(for: target.backupPath)]
        let assets = folders.map { destination.appendingPathComponent($0).path }
        if let conflict = (sidecars + backups + assets).first(where: fm.fileExists(atPath:)) {
            throw StorageMigrationError.migrationFailed(CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: conflict]))
        }

        var installed: [URL] = []
        do {
            let stage = destination.appendingPathComponent(".migration-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: stage, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: stage) }
            let database = URL(fileURLWithPath: manager.databasePaths(for: stage.path).dbPath)
            try manager.writeStorageSnapshot(to: database, under: sourceLease)
            var copied: [URL] = []
            for name in folders {
                let folder = source.appendingPathComponent(name)
                guard fm.fileExists(atPath: folder.path) else { continue }
                let copy = stage.appendingPathComponent(name)
                try fm.copyItem(at: folder, to: copy)
                copied.append(copy)
            }

            if fm.fileExists(atPath: originalBlobs),
               !DeckSQLManager.updateBlobPaths(inDatabaseAt: database.path, oldBlobsPath: originalBlobs,
                                               newBlobsPath: manager.blobsDirectoryPath(for: newPath)) {
                throw CocoaError(.fileWriteUnknown)
            }
            guard DeckSQLManager.moveReceivedPaths(inDatabaseAt: database.path, from: oldPath, to: newPath) else {
                throw CocoaError(.fileWriteUnknown)
            }

            // Only the staged database file moves. Include any WAL from rewriting its paths.
            if fm.fileExists(atPath: database.path + "-wal"), !DeckSQLManager.checkpointWAL(at: database.path) {
                throw StorageMigrationError.walCheckpointFailed
            }

            for entry in copied + [database] {
                let path = destination.appendingPathComponent(entry.lastPathComponent)
                try fm.moveItem(at: entry, to: path)
                installed.append(path)
            }
        } catch {
            for path in installed.reversed() { try? fm.removeItem(at: path) }
            throw StorageMigrationError.migrationFailed(error)
        }
        Task(priority: .utility) {
            await StorageMaintenanceService.shared.invalidateActiveSnapshot()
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
