// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

//  One-click storage/database maintenance:
//  - Purge items beyond retention
//  - Remove missing-file records
//  - Remove broken blobs + orphan blobs
//  - Clean logs/caches
//  - Optimize DB (checkpoint/optimize/vacuum when worthwhile)
//  - Create a small rollback snapshot (default 5 minutes)
//

import Compression
import Foundation
import os.lock
import SQLite

actor StorageMaintenanceService {
    static let shared = StorageMaintenanceService()

    // MARK: - Public Models

    enum Action: String, Codable, Sendable {
        case maintenance
        case rollback
    }

    struct SnapshotBlob: Codable, Sendable {
        let filename: String
        let storedFilename: String
        let isCompressed: Bool
        let originalBytes: Int64
        let storedBytes: Int64
    }

    struct SnapshotMetadata: Codable, Sendable, Identifiable {
        let id: String
        let createdAt: Date
        let expiresAt: Date
        let snapshotDirectory: String
        let snapshotDBFilename: String
        let snapshotDBCompressed: Bool
        let blobs: [SnapshotBlob]
        let affectedItemCount: Int
        let snapshotBytes: Int64
        /// File clips among the deleted rows, whose files from other devices go when the snapshot goes.
        var receivedClipIDs: [String]?
        /// Security Mode encryption state at snapshot creation time (S04).
        var isEncrypted: Bool?
    }

    struct Report: Identifiable, Sendable {
        let id = UUID()
        let action: Action
        let startedAt: Date
        let finishedAt: Date
        let duration: TimeInterval

        let retentionDays: Int

        let expiredCandidateCount: Int
        let missingFileCandidateCount: Int
        let brokenBlobCandidateCount: Int
        let deletedItemCount: Int
        let restoredItemCount: Int

        let deletedBlobFileCount: Int
        let orphanBlobFileCount: Int
        let orphanBlobBytesRemoved: Int64
        let removedLogFileCount: Int
        let removedCacheFileCount: Int
        let cacheBytesRemoved: Int64

        let storageBytesBefore: Int64
        let storageBytesAfter: Int64
        let dbBytesBefore: Int64
        let dbBytesAfter: Int64
        let walBytesBefore: Int64
        let walBytesAfter: Int64

        let didWalCheckpoint: Bool
        let didOptimize: Bool
        let didVacuum: Bool

        let snapshot: SnapshotMetadata?

        let warnings: [String]
    }

    let snapshotDefaultsKey = "com.deck.storageMaintenance.snapshot"
    var cachedSnapshot: SnapshotMetadata?
    var stagedSnapshotId: String?
    var activeRollbackSnapshotId: String?
    var snapshotInvalidationGeneration: UInt64 = 0
    var pendingSnapshotInvalidation = false
    var expiryTask: Task<Void, Never>?
    var isRunning = false {
        didSet {
            let value = isRunning
            runningFlag.withLock { $0 = value }
        }
    }
    private let runningFlag = OSAllocatedUnfairLock(initialState: false)
    var isWorking: Bool { isRunning }
    /// Non-blocking snapshot of `isWorking` for synchronous hand-over checks.
    nonisolated var isWorkingSync: Bool { runningFlag.withLock { $0 } }
    var isSnapshotExpirySuspended = false

    private init() {
        cachedSnapshot = Self.loadSnapshotFromDefaults(key: snapshotDefaultsKey)
        Task.detached(priority: .utility) { [snapshotDefaultsKey] in
            await StorageMaintenanceService.shared.cleanupExpiredSnapshotIfNeeded(defaultsKey: snapshotDefaultsKey)
        }
    }

    // MARK: - Public API

    func activeSnapshot() -> SnapshotMetadata? {
        guard let snapshot = cachedSnapshot else { return nil }
        if snapshot.expiresAt <= Date() { return nil }
        if !FileManager.default.fileExists(atPath: snapshot.snapshotDirectory) { return nil }
        return snapshot
    }

    func runMaintenance(retentionDays: Int) async -> Report {
        if isRunning {
            return Report(
                action: .maintenance,
                startedAt: Date(),
                finishedAt: Date(),
                duration: 0,
                retentionDays: retentionDays,
                expiredCandidateCount: 0,
                missingFileCandidateCount: 0,
                brokenBlobCandidateCount: 0,
                deletedItemCount: 0,
                restoredItemCount: 0,
                deletedBlobFileCount: 0,
                orphanBlobFileCount: 0,
                orphanBlobBytesRemoved: 0,
                removedLogFileCount: 0,
                removedCacheFileCount: 0,
                cacheBytesRemoved: 0,
                storageBytesBefore: 0,
                storageBytesAfter: 0,
                dbBytesBefore: 0,
                dbBytesAfter: 0,
                walBytesBefore: 0,
                walBytesAfter: 0,
                didWalCheckpoint: false,
                didOptimize: false,
                didVacuum: false,
                snapshot: nil,
                warnings: [NSLocalizedString("已有整理任务在运行，请稍后再试。", comment: "Maintenance already running")]
            )
        }

        isRunning = true
        defer {
            isRunning = false
            if pendingSnapshotInvalidation {
                Task { await self.flushPendingSnapshotInvalidation() }
            }
        }

        let startedAt = Date()
        var warnings: [String] = []

        let storagePath = await MainActor.run { DeckSQLManager.shared.getStorageDirectory() }
        let storageDir = URL(fileURLWithPath: storagePath, isDirectory: true)
        let dbURL = storageDir.appendingPathComponent("Deck.sqlite3")
        let walURL = storageDir.appendingPathComponent("Deck.sqlite3-wal")
        let blobsDir = storageDir.appendingPathComponent("Blobs", isDirectory: true)
        let snapshotsRoot = storageDir.appendingPathComponent("MaintenanceSnapshots", isDirectory: true)

        let storageBefore = Self.directorySize(at: storageDir)
        let dbBefore = Self.fileSize(at: dbURL)
        let walBefore = Self.fileSize(at: walURL)

        // 1) Quick DB health check (avoid destructive operations if it fails)
        let quickCheck = await DeckSQLManager.shared.pragmaQuickCheck()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let dbLooksHealthy = quickCheck?.lowercased() == "ok"

        if !dbLooksHealthy {
            let msg = String(
                format: NSLocalizedString(
                    "数据库自检未通过：%@。已跳过记录删除/修复（仅清理缓存/日志）。建议使用“数据库恢复备份”或先导出数据。",
                    comment: "Quick check failed"
                ),
                quickCheck ?? "unknown"
            )
            warnings.append(msg)
        }

        // 2) Determine candidates
        // Retention purge should only apply to untagged items (tag_id == -1).
        // Tagged items are considered user-curated and should not be removed by retention cleanup.

        var retentionCutoff: Int64?
        var expiredIds: [Int64] = []
        var missingFileIds: [Int64] = []
        var brokenBlobIds: [Int64] = []

        if dbLooksHealthy {
            if retentionDays > 0 {
                let now = Date().timeIntervalSince1970
                let cutoff = Int64(now) - Int64(retentionDays) * 24 * 60 * 60
                retentionCutoff = cutoff
                expiredIds = await DeckSQLManager.shared.fetchIds(
                    filter: (Col.ts < cutoff) && (Col.tagId == -1),
                    storageDirectory: storageDir
                )
            }

            // Proactively scan missing file-url entries
            missingFileIds = await scanMissingFileURLItems(storageDirectory: storageDir)

            // Broken blobs
            brokenBlobIds = await scanBrokenBlobRecords(blobBaseDirectory: blobsDir)
        }

        let repairIds = Set(missingFileIds).union(brokenBlobIds)
        let deleteIds = repairIds.union(expiredIds).sorted()

        // 3–4) Prepare the rollback snapshot and apply the deletion plan.
        var snapshot: SnapshotMetadata?
        var deletedCount = 0
        var deletedBlobPaths: [String] = []
        var didWalCheckpoint = false
        var didOptimize = false
        var didVacuum = false

        if !deleteIds.isEmpty {
            let startInvalidationGeneration = snapshotInvalidationGeneration
            let snapshotDir = snapshotsRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
            stagedSnapshotId = snapshotDir.lastPathComponent
            defer {
                stagedSnapshotId = nil
                if snapshot == nil {
                    try? FileManager.default.removeItem(at: snapshotDir)
                }
            }

            do {
                guard let lease = await BlobStorage.acquireStagingLease(in: storageDir) else {
                    throw DeckSQLManager.ImportError.databaseUnavailable
                }
                let (stagedSnapshot, snapshotBlobs) = try await createSnapshot(
                    for: deleteIds,
                    snapshotDir: snapshotDir,
                    lease: lease
                )
                let snapshotDBPath = snapshotDir.appendingPathComponent(stagedSnapshot.snapshotDBFilename).path
                let encodedSnapshot = try JSONEncoder().encode(stagedSnapshot)
                let defaultsKey = snapshotDefaultsKey
                let previousEncodedSnapshot = UserDefaults.standard.data(forKey: defaultsKey)

                // Keep the previous snapshot active until SQLite commits the new plan.
                isSnapshotExpirySuspended = true
                let result = await DeckSQLManager.shared.deleteMaintenanceBatch(
                    ids: deleteIds,
                    repairIds: repairIds,
                    retentionCutoff: retentionCutoff,
                    snapshotBlobs: snapshotBlobs,
                    lease: lease
                ) {
                    // Save the recovery metadata before this transaction commits.
                    guard FileManager.default.fileExists(atPath: snapshotDBPath) else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    UserDefaults.standard.set(encodedSnapshot, forKey: defaultsKey)
                }
                isSnapshotExpirySuspended = false

                if let result {
                    deletedCount = result
                    deletedBlobPaths = snapshotBlobs.map(\.blobPath)
                    if snapshotInvalidationGeneration == startInvalidationGeneration && !pendingSnapshotInvalidation {
                        setActiveSnapshot(stagedSnapshot)
                        snapshot = stagedSnapshot
                    } else {
                        clearSnapshotAndDeleteFiles(stagedSnapshot)
                    }
                } else {
                    if snapshotInvalidationGeneration == startInvalidationGeneration && !pendingSnapshotInvalidation {
                        if let previousEncodedSnapshot {
                            UserDefaults.standard.set(previousEncodedSnapshot, forKey: defaultsKey)
                        } else {
                            UserDefaults.standard.removeObject(forKey: defaultsKey)
                        }
                        resumeSnapshotExpiry()
                    } else {
                        UserDefaults.standard.removeObject(forKey: defaultsKey)
                    }
                    await log.warn("Storage maintenance could not commit the deletion plan; keeping the previous rollback snapshot")
                }
            } catch {
                warnings.append(String(format: NSLocalizedString("创建撤回快照失败：%@（已跳过记录删除）", comment: "Snapshot creation failed"), error.localizedDescription))
            }
        }

        // Snapshot staging has released its shared lease before file cleanup requests exclusivity.
        let deletedBlobFileCount = if deletedBlobPaths.isEmpty {
            0
        } else {
            await BlobStorage.shared.removeUnreferenced(paths: deletedBlobPaths, in: storageDir)
        }

        // 5) Orphan blob cleanup
        let orphanResult: CleanupResult
        if dbLooksHealthy {
            orphanResult = await cleanupOrphanBlobs(blobBaseDirectory: blobsDir)
        } else {
            orphanResult = CleanupResult(removedCount: 0, removedBytes: 0, warnings: [])
        }

        // 6) Logs / caches
        let logResult = cleanupOldLogs()
        let cacheResult = cleanupCachesAndTemps()

        // 7) DB maintenance
        if dbLooksHealthy {
            didWalCheckpoint = await DeckSQLManager.shared.walCheckpointTruncate()
            didOptimize = await DeckSQLManager.shared.pragmaOptimize()

            // Vacuum is expensive. Only do it when there is meaningful freelist to reclaim.
            let info = await DeckSQLManager.shared.fetchPageInfo()
            let freelistBytes = info.freelistCount * info.pageSize
            let maybeWorthIt = freelistBytes >= 8 * 1024 * 1024
                || (info.pageCount > 0 && Double(info.freelistCount) / Double(info.pageCount) >= 0.20)
            if maybeWorthIt {
                let vecAvailable = await DeckSQLManager.shared.isVecSearchAvailable
                if vecAvailable {
                    warnings.append(NSLocalizedString("检测到向量索引已启用，已跳过 VACUUM 以降低 sqlite-vec 索引损坏风险。", comment: "Skip vacuum when vec is enabled"))
                } else {
                    didVacuum = await DeckSQLManager.shared.vacuumNow(reason: "storage-maintenance")
                }
            }
        }

        // 9) Refresh app state (avoid stale UI)
        if dbLooksHealthy {
            await DeckDataStore.shared.loadInitialData()
        }

        let storageAfter = Self.directorySize(at: storageDir)
        let dbAfter = Self.fileSize(at: dbURL)
        let walAfter = Self.fileSize(at: walURL)

        let finishedAt = Date()
        return Report(
            action: .maintenance,
            startedAt: startedAt,
            finishedAt: finishedAt,
            duration: finishedAt.timeIntervalSince(startedAt),
            retentionDays: retentionDays,
            expiredCandidateCount: expiredIds.count,
            missingFileCandidateCount: missingFileIds.count,
            brokenBlobCandidateCount: brokenBlobIds.count,
            deletedItemCount: deletedCount,
            restoredItemCount: 0,
            deletedBlobFileCount: deletedBlobFileCount,
            orphanBlobFileCount: orphanResult.removedCount,
            orphanBlobBytesRemoved: orphanResult.removedBytes,
            removedLogFileCount: logResult.removedCount,
            removedCacheFileCount: cacheResult.removedCount,
            cacheBytesRemoved: cacheResult.removedBytes,
            storageBytesBefore: storageBefore,
            storageBytesAfter: storageAfter,
            dbBytesBefore: dbBefore,
            dbBytesAfter: dbAfter,
            walBytesBefore: walBefore,
            walBytesAfter: walAfter,
            didWalCheckpoint: didWalCheckpoint,
            didOptimize: didOptimize,
            didVacuum: didVacuum,
            snapshot: snapshot,
            warnings: warnings + orphanResult.warnings + logResult.warnings + cacheResult.warnings
        )
    }

    /// Roll back the last maintenance (if still within the snapshot window).
    func rollbackLastMaintenance() async -> Report {
        let currentRetentionDays = await MainActor.run { DeckUserDefaults.historyRetentionDays }
        if isRunning {
            return Report(
                action: .rollback,
                startedAt: Date(),
                finishedAt: Date(),
                duration: 0,
                retentionDays: currentRetentionDays,
                expiredCandidateCount: 0,
                missingFileCandidateCount: 0,
                brokenBlobCandidateCount: 0,
                deletedItemCount: 0,
                restoredItemCount: 0,
                deletedBlobFileCount: 0,
                orphanBlobFileCount: 0,
                orphanBlobBytesRemoved: 0,
                removedLogFileCount: 0,
                removedCacheFileCount: 0,
                cacheBytesRemoved: 0,
                storageBytesBefore: 0,
                storageBytesAfter: 0,
                dbBytesBefore: 0,
                dbBytesAfter: 0,
                walBytesBefore: 0,
                walBytesAfter: 0,
                didWalCheckpoint: false,
                didOptimize: false,
                didVacuum: false,
                snapshot: nil,
                warnings: [NSLocalizedString("已有整理任务在运行，请稍后再试。", comment: "Maintenance already running")]
            )
        }

        isRunning = true
        let rollbackInvalidationGeneration = snapshotInvalidationGeneration
        defer {
            activeRollbackSnapshotId = nil
            isRunning = false
            if pendingSnapshotInvalidation {
                Task { await self.flushPendingSnapshotInvalidation() }
            }
        }

        let startedAt = Date()
        var warnings: [String] = []

        guard let snapshot = activeSnapshot() else {
            let finishedAt = Date()
            return Report(
                action: .rollback,
                startedAt: startedAt,
                finishedAt: finishedAt,
                duration: finishedAt.timeIntervalSince(startedAt),
                retentionDays: currentRetentionDays,
                expiredCandidateCount: 0,
                missingFileCandidateCount: 0,
                brokenBlobCandidateCount: 0,
                deletedItemCount: 0,
                restoredItemCount: 0,
                deletedBlobFileCount: 0,
                orphanBlobFileCount: 0,
                orphanBlobBytesRemoved: 0,
                removedLogFileCount: 0,
                removedCacheFileCount: 0,
                cacheBytesRemoved: 0,
                storageBytesBefore: 0,
                storageBytesAfter: 0,
                dbBytesBefore: 0,
                dbBytesAfter: 0,
                walBytesBefore: 0,
                walBytesAfter: 0,
                didWalCheckpoint: false,
                didOptimize: false,
                didVacuum: false,
                snapshot: nil,
                warnings: [NSLocalizedString("没有可撤回的整理快照（可能已过期/已被清理）。", comment: "No snapshot")]
            )
        }

        activeRollbackSnapshotId = snapshot.id
        let currentSecurityMode = await MainActor.run { DeckUserDefaults.securityModeEnabled }
        if let recordedEncrypted = snapshot.isEncrypted, recordedEncrypted != currentSecurityMode {
            clearSnapshotAndDeleteFiles(snapshot)
            let finishedAt = Date()
            return Report(
                action: .rollback,
                startedAt: startedAt,
                finishedAt: finishedAt,
                duration: finishedAt.timeIntervalSince(startedAt),
                retentionDays: currentRetentionDays,
                expiredCandidateCount: 0,
                missingFileCandidateCount: 0,
                brokenBlobCandidateCount: 0,
                deletedItemCount: 0,
                restoredItemCount: 0,
                deletedBlobFileCount: 0,
                orphanBlobFileCount: 0,
                orphanBlobBytesRemoved: 0,
                removedLogFileCount: 0,
                removedCacheFileCount: 0,
                cacheBytesRemoved: 0,
                storageBytesBefore: 0,
                storageBytesAfter: 0,
                dbBytesBefore: 0,
                dbBytesAfter: 0,
                walBytesBefore: 0,
                walBytesAfter: 0,
                didWalCheckpoint: false,
                didOptimize: false,
                didVacuum: false,
                snapshot: nil,
                warnings: [NSLocalizedString("安全模式状态已更改，旧整理快照已自动失效。", comment: "Snapshot invalidated by security mode change")]
            )
        }

        isSnapshotExpirySuspended = true
        defer {
            isSnapshotExpirySuspended = false
            resumeSnapshotExpiry()
        }
        let snapshotDir = URL(fileURLWithPath: snapshot.snapshotDirectory, isDirectory: true)
        let storageDir = snapshotDir.deletingLastPathComponent().deletingLastPathComponent()
        let dbURL = storageDir.appendingPathComponent("Deck.sqlite3")
        let walURL = storageDir.appendingPathComponent("Deck.sqlite3-wal")

        let storageBefore = Self.directorySize(at: storageDir)
        let dbBefore = Self.fileSize(at: dbURL)
        let walBefore = Self.fileSize(at: walURL)

        let compressedDBURL = snapshotDir.appendingPathComponent(snapshot.snapshotDBFilename)
        let tempDBURL = snapshotDir.appendingPathComponent("snapshot.sqlite3")
        let snapshotBlobsDir = snapshotDir.appendingPathComponent("blobs", isDirectory: true)

        do {
            guard FileManager.default.fileExists(atPath: compressedDBURL.path),
                  snapshot.blobs.allSatisfy({
                      FileManager.default.fileExists(atPath: snapshotBlobsDir.appendingPathComponent($0.storedFilename).path)
                  }) else {
                throw CocoaError(.fileNoSuchFile)
            }
            if snapshot.snapshotDBCompressed {
                try? FileManager.default.removeItem(at: tempDBURL)
                try Self.transcodeFile(
                    source: compressedDBURL,
                    destination: tempDBURL,
                    operation: COMPRESSION_STREAM_DECODE,
                    algorithm: COMPRESSION_LZFSE
                )
            }

            let restoreDBPath = snapshot.snapshotDBCompressed ? tempDBURL.path : compressedDBURL.path
            // For pre-1.4.8 snapshots without `isEncrypted`, verify every row in the decoded snapshot DB
            // matches `currentSecurityMode` before restoring so valid 1.4.7 snapshots still work cleanly.
            // Without the key nobody can tell, and the snapshot stays.
            let key = currentSecurityMode ? await SecurityService.requestKey() : nil
            guard !currentSecurityMode || key != nil else { throw CocoaError(.fileReadNoPermission) }
            if snapshot.isEncrypted == nil,
               !Self.snapshotDatabaseMatchesSecurityMode(
                   atPath: restoreDBPath,
                   blobs: snapshot.blobs,
                   expectedEncrypted: currentSecurityMode,
                   key: key
               ) {
                clearSnapshotAndDeleteFiles(snapshot)
                let finishedAt = Date()
                return Report(
                    action: .rollback,
                    startedAt: startedAt,
                    finishedAt: finishedAt,
                    duration: finishedAt.timeIntervalSince(startedAt),
                    retentionDays: currentRetentionDays,
                    expiredCandidateCount: 0,
                    missingFileCandidateCount: 0,
                    brokenBlobCandidateCount: 0,
                    deletedItemCount: 0,
                    restoredItemCount: 0,
                    deletedBlobFileCount: 0,
                    orphanBlobFileCount: 0,
                    orphanBlobBytesRemoved: 0,
                    removedLogFileCount: 0,
                    removedCacheFileCount: 0,
                    cacheBytesRemoved: 0,
                    storageBytesBefore: storageBefore,
                    storageBytesAfter: Self.directorySize(at: storageDir),
                    dbBytesBefore: dbBefore,
                    dbBytesAfter: Self.fileSize(at: dbURL),
                    walBytesBefore: walBefore,
                    walBytesAfter: Self.fileSize(at: walURL),
                    didWalCheckpoint: false,
                    didOptimize: false,
                    didVacuum: false,
                    snapshot: nil,
                    warnings: [NSLocalizedString("安全模式状态已更改，旧整理快照已自动失效。", comment: "Snapshot invalidated by security mode change")]
                )
            }

            guard let lease = await BlobStorage.acquireStagingLease(in: storageDir) else {
                throw DeckSQLManager.ImportError.databaseUnavailable
            }
            defer { withExtendedLifetime(lease) {} }

            guard snapshotInvalidationGeneration == rollbackInvalidationGeneration && !pendingSnapshotInvalidation else {
                throw CancellationError()
            }

            let blobsDir = storageDir.appendingPathComponent("Blobs", isDirectory: true)
            try? FileManager.default.createDirectory(at: blobsDir, withIntermediateDirectories: true)

            for blob in snapshot.blobs {
                let src = snapshotBlobsDir.appendingPathComponent(blob.storedFilename)
                let dst = blobsDir.appendingPathComponent(blob.filename)
                if FileManager.default.fileExists(atPath: dst.path) {
                    // Unlikely: name collision. Don't clobber.
                    warnings.append(String(format: NSLocalizedString("跳过恢复 blob（目标已存在）：%@", comment: "Blob exists"), blob.filename))
                    continue
                }

                let stagedBlob = blobsDir.appendingPathComponent(".restore-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: stagedBlob) }
                if blob.isCompressed {
                    try Self.transcodeFile(
                        source: src,
                        destination: stagedBlob,
                        operation: COMPRESSION_STREAM_DECODE,
                        algorithm: COMPRESSION_LZFSE
                    )
                } else {
                    try FileManager.default.copyItem(at: src, to: stagedBlob)
                }
                guard Self.fileSize(at: stagedBlob) == blob.originalBytes else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                try FileManager.default.moveItem(at: stagedBlob, to: dst)
            }
            let restored = try await DeckSQLManager.shared.restoreSnapshotDatabase(from: restoreDBPath, lease: lease)

            let didWalCheckpoint = await DeckSQLManager.shared.walCheckpointTruncate()
            let didOptimize = await DeckSQLManager.shared.pragmaOptimize()

            await DeckDataStore.shared.loadInitialData()

            clearSnapshotAndDeleteFiles(snapshot)

            let storageAfter = Self.directorySize(at: storageDir)
            let dbAfter = Self.fileSize(at: dbURL)
            let walAfter = Self.fileSize(at: walURL)

            let finishedAt = Date()
            return Report(
                action: .rollback,
                startedAt: startedAt,
                finishedAt: finishedAt,
                duration: finishedAt.timeIntervalSince(startedAt),
                retentionDays: currentRetentionDays,
                expiredCandidateCount: 0,
                missingFileCandidateCount: 0,
                brokenBlobCandidateCount: 0,
                deletedItemCount: 0,
                restoredItemCount: restored,
                deletedBlobFileCount: 0,
                orphanBlobFileCount: 0,
                orphanBlobBytesRemoved: 0,
                removedLogFileCount: 0,
                removedCacheFileCount: 0,
                cacheBytesRemoved: 0,
                storageBytesBefore: storageBefore,
                storageBytesAfter: storageAfter,
                dbBytesBefore: dbBefore,
                dbBytesAfter: dbAfter,
                walBytesBefore: walBefore,
                walBytesAfter: walAfter,
                didWalCheckpoint: didWalCheckpoint,
                didOptimize: didOptimize,
                didVacuum: false,
                snapshot: snapshot,
                warnings: warnings
            )
        } catch {
            warnings.append(String(format: NSLocalizedString("撤回失败：%@", comment: "Rollback failed"), error.localizedDescription))
            let finishedAt = Date()
            return Report(
                action: .rollback,
                startedAt: startedAt,
                finishedAt: finishedAt,
                duration: finishedAt.timeIntervalSince(startedAt),
                retentionDays: currentRetentionDays,
                expiredCandidateCount: 0,
                missingFileCandidateCount: 0,
                brokenBlobCandidateCount: 0,
                deletedItemCount: 0,
                restoredItemCount: 0,
                deletedBlobFileCount: 0,
                orphanBlobFileCount: 0,
                orphanBlobBytesRemoved: 0,
                removedLogFileCount: 0,
                removedCacheFileCount: 0,
                cacheBytesRemoved: 0,
                storageBytesBefore: 0,
                storageBytesAfter: 0,
                dbBytesBefore: 0,
                dbBytesAfter: 0,
                walBytesBefore: 0,
                walBytesAfter: 0,
                didWalCheckpoint: false,
                didOptimize: false,
                didVacuum: false,
                snapshot: snapshot,
                warnings: warnings
            )
        }
    }
}
