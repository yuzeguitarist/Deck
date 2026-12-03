// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

//  One-click storage/database maintenance:
//  - Purge items beyond retention
//  - Remove missing-file records
//  - Remove broken blobs + orphan blobs
//  - Clean logs/caches
//  - Optimize DB (checkpoint/optimize/vacuum when worthwhile)
//  - Create a small rollback snapshot (default 5 minutes)
//

import AppKit
import Compression
import Foundation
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

        let binaryScannedFileCount: Int
        let binaryCandidateFileCount: Int
        let binaryPotentialFreedBytes: Int64
        let binarySlimmedFileCount: Int
        let binaryFreedBytes: Int64
        let binaryCleanupAttempted: Bool
        let binaryRequiredAdmin: Bool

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

    private let snapshotDefaultsKey = "com.deck.storageMaintenance.snapshot"
    private var cachedSnapshot: SnapshotMetadata?
    private var stagedSnapshotId: String?
    private var expiryTask: Task<Void, Never>?
    private var isRunning = false
    private var isSnapshotExpirySuspended = false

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
                binaryScannedFileCount: 0,
                binaryCandidateFileCount: 0,
                binaryPotentialFreedBytes: 0,
                binarySlimmedFileCount: 0,
                binaryFreedBytes: 0,
                binaryCleanupAttempted: false,
                binaryRequiredAdmin: false,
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
        defer { isRunning = false }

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
                    setActiveSnapshot(stagedSnapshot)
                    snapshot = stagedSnapshot
                    deletedCount = result
                    deletedBlobPaths = snapshotBlobs.map(\.blobPath)
                } else {
                    if let previousEncodedSnapshot {
                        UserDefaults.standard.set(previousEncodedSnapshot, forKey: defaultsKey)
                    } else {
                        UserDefaults.standard.removeObject(forKey: defaultsKey)
                    }
                    resumeSnapshotExpiry()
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

        // 7) App binary slimming is disabled by default and no longer triggered from maintenance.
        let binarySlimReport = AppBinarySlimmingService.Report.empty

        // 8) DB maintenance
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
            binaryScannedFileCount: binarySlimReport.scannedFileCount,
            binaryCandidateFileCount: binarySlimReport.candidateFileCount,
            binaryPotentialFreedBytes: binarySlimReport.potentialFreedBytes,
            binarySlimmedFileCount: binarySlimReport.slimmedFileCount,
            binaryFreedBytes: binarySlimReport.freedBytes,
            binaryCleanupAttempted: binarySlimReport.attemptedCleanup,
            binaryRequiredAdmin: binarySlimReport.requiredAdmin,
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
                binaryScannedFileCount: 0,
                binaryCandidateFileCount: 0,
                binaryPotentialFreedBytes: 0,
                binarySlimmedFileCount: 0,
                binaryFreedBytes: 0,
                binaryCleanupAttempted: false,
                binaryRequiredAdmin: false,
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
        defer { isRunning = false }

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
                binaryScannedFileCount: 0,
                binaryCandidateFileCount: 0,
                binaryPotentialFreedBytes: 0,
                binarySlimmedFileCount: 0,
                binaryFreedBytes: 0,
                binaryCleanupAttempted: false,
                binaryRequiredAdmin: false,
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
            guard let lease = await BlobStorage.acquireStagingLease(in: storageDir) else {
                throw DeckSQLManager.ImportError.databaseUnavailable
            }
            defer { withExtendedLifetime(lease) {} }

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
                binaryScannedFileCount: 0,
                binaryCandidateFileCount: 0,
                binaryPotentialFreedBytes: 0,
                binarySlimmedFileCount: 0,
                binaryFreedBytes: 0,
                binaryCleanupAttempted: false,
                binaryRequiredAdmin: false,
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
                binaryScannedFileCount: 0,
                binaryCandidateFileCount: 0,
                binaryPotentialFreedBytes: 0,
                binarySlimmedFileCount: 0,
                binaryFreedBytes: 0,
                binaryCleanupAttempted: false,
                binaryRequiredAdmin: false,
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

    // MARK: - Snapshot Management

    private func setActiveSnapshot(_ snapshot: SnapshotMetadata) {
        let previous = cachedSnapshot
        cachedSnapshot = snapshot

        // The new snapshot is on disk and the deletion transaction has committed.
        if let previous, previous.id != snapshot.id {
            let previousDir = URL(fileURLWithPath: previous.snapshotDirectory, isDirectory: true)
            try? FileManager.default.removeItem(at: previousDir)
        }

        scheduleExpiry(for: snapshot)
    }

    private func scheduleExpiry(for snapshot: SnapshotMetadata) {
        expiryTask?.cancel()
        let snapshotId = snapshot.id
        let delay = snapshot.expiresAt.timeIntervalSinceNow
        guard delay > 0 else { return }

        expiryTask = Task.detached(priority: .utility) {
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                return
            }

            if Task.isCancelled { return }
            await StorageMaintenanceService.shared.expireSnapshotIfCurrent(snapshotId: snapshotId)
        }
    }

    private func expireSnapshotIfCurrent(snapshotId: String) {
        guard !isSnapshotExpirySuspended, let snapshot = cachedSnapshot, snapshot.id == snapshotId else { return }
        clearSnapshotAndDeleteFiles(snapshot)
    }

    private func resumeSnapshotExpiry() {
        guard let snapshot = cachedSnapshot else { return }
        if snapshot.expiresAt <= Date() {
            clearSnapshotAndDeleteFiles(snapshot)
        } else {
            scheduleExpiry(for: snapshot)
        }
    }

    private func cleanupExpiredSnapshotIfNeeded(defaultsKey: String) async {
        guard !isSnapshotExpirySuspended else { return }
        guard let snapshot = cachedSnapshot else {
            await cleanupDanglingSnapshotDirectories()
            return
        }
        guard snapshot.expiresAt > Date(),
              FileManager.default.fileExists(atPath: snapshot.snapshotDirectory) else {
            clearSnapshotAndDeleteFiles(snapshot)
            await cleanupDanglingSnapshotDirectories()
            return
        }
        scheduleExpiry(for: snapshot)
    }

    private func cleanupDanglingSnapshotDirectories() async {
        let storagePath = await MainActor.run { DeckSQLManager.shared.getStorageDirectory() }
        let root = URL(fileURLWithPath: storagePath, isDirectory: true)
            .appendingPathComponent("MaintenanceSnapshots", isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path) else { return }

        let keepId = cachedSnapshot?.id
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        for url in contents {
            guard url.hasDirectoryPath else { continue }
            let id = url.lastPathComponent
            if id == keepId || id == stagedSnapshotId { continue }
            // Only delete directories older than 24 hours to be safe.
            guard let modDate = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
            if modDate < Date().addingTimeInterval(-24 * 60 * 60) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private func clearSnapshotAndDeleteFiles(_ snapshot: SnapshotMetadata) {
        expiryTask?.cancel()
        expiryTask = nil

        let snapshotDir = URL(fileURLWithPath: snapshot.snapshotDirectory, isDirectory: true)
        try? FileManager.default.removeItem(at: snapshotDir)
        cachedSnapshot = nil
        UserDefaults.standard.removeObject(forKey: snapshotDefaultsKey)
    }

    private static func loadSnapshotFromDefaults(key: String) -> SnapshotMetadata? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        do {
            return try JSONDecoder().decode(SnapshotMetadata.self, from: data)
        } catch {
            return nil
        }
    }

    // MARK: - Core Steps

    private func createSnapshot(
        for deleteIds: [Int64],
        snapshotDir: URL,
        lease: BlobStorage.LifecycleLease
    ) async throws -> (SnapshotMetadata, [DeckSQLManager.BlobRecord]) {
        try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
        let blobsDir = snapshotDir.appendingPathComponent("blobs", isDirectory: true)
        try FileManager.default.createDirectory(at: blobsDir, withIntermediateDirectories: true)

        // 1) DB diff (selected rows) -> sqlite file
        let rawDB = snapshotDir.appendingPathComponent("snapshot.sqlite3")
        try? FileManager.default.removeItem(at: rawDB)
        let blobRecords = try await DeckSQLManager.shared.exportSnapshotDatabase(
            ids: deleteIds, to: rawDB.path, lease: lease
        )

        // Compress snapshot DB (and keep the smaller one).
        let compressedDB = snapshotDir.appendingPathComponent("snapshot.sqlite3.lzfse")
        try? FileManager.default.removeItem(at: compressedDB)
        try Self.transcodeFile(source: rawDB, destination: compressedDB, operation: COMPRESSION_STREAM_ENCODE, algorithm: COMPRESSION_LZFSE)
        let rawBytes = Self.fileSize(at: rawDB)
        let compressedBytes = Self.fileSize(at: compressedDB)

        let keepCompressed = compressedBytes > 0 && compressedBytes < rawBytes
        let dbFilename: String
        let dbCompressed: Bool
        if keepCompressed {
            try? FileManager.default.removeItem(at: rawDB)
            dbFilename = compressedDB.lastPathComponent
            dbCompressed = true
        } else {
            try? FileManager.default.removeItem(at: compressedDB)
            dbFilename = rawDB.lastPathComponent
            dbCompressed = false
        }

        // 2) Blob diffs
        var snapshotBlobs: [SnapshotBlob] = []
        snapshotBlobs.reserveCapacity(blobRecords.count)
        let liveBlobsDir = lease.storageDirectory.appendingPathComponent("Blobs", isDirectory: true)

        for record in blobRecords {
            let path = record.blobPath
            guard !path.isEmpty else { continue }
            let storedURL = URL(fileURLWithPath: path)
            let src = FileManager.default.fileExists(atPath: storedURL.path)
                ? storedURL
                : liveBlobsDir.appendingPathComponent(storedURL.lastPathComponent)
            guard FileManager.default.fileExists(atPath: src.path) else { continue }

            let filename = src.lastPathComponent
            let originalBytes = Self.fileSize(at: src)

            // Decide whether to attempt compression.
            let mayCompress = Self.shouldCompressBlob(at: src)

            if mayCompress {
                let dstCompressedName = filename + ".lzfse"
                let dstCompressed = blobsDir.appendingPathComponent(dstCompressedName)
                try? FileManager.default.removeItem(at: dstCompressed)
                do {
                    try Self.transcodeFile(source: src, destination: dstCompressed, operation: COMPRESSION_STREAM_ENCODE, algorithm: COMPRESSION_LZFSE)
                    let storedBytes = Self.fileSize(at: dstCompressed)
                    if storedBytes > 0 && storedBytes < originalBytes {
                        snapshotBlobs.append(SnapshotBlob(
                            filename: filename,
                            storedFilename: dstCompressedName,
                            isCompressed: true,
                            originalBytes: originalBytes,
                            storedBytes: storedBytes
                        ))
                        continue
                    } else {
                        // Compression not worth it.
                        try? FileManager.default.removeItem(at: dstCompressed)
                    }
                } catch {
                    try? FileManager.default.removeItem(at: dstCompressed)
                }
            }

            let dst = blobsDir.appendingPathComponent(filename)
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.copyItem(at: src, to: dst)
            snapshotBlobs.append(SnapshotBlob(
                filename: filename,
                storedFilename: filename,
                isCompressed: false,
                originalBytes: originalBytes,
                storedBytes: Self.fileSize(at: dst)
            ))
        }

        // Snapshot window: 5 minutes.
        let createdAt = Date()
        let expiresAt = createdAt.addingTimeInterval(5 * 60)

        let snapshotBytes = Self.directorySize(at: snapshotDir)

        let metadata = SnapshotMetadata(
            id: snapshotDir.lastPathComponent,
            createdAt: createdAt,
            expiresAt: expiresAt,
            snapshotDirectory: snapshotDir.path,
            snapshotDBFilename: dbFilename,
            snapshotDBCompressed: dbCompressed,
            blobs: snapshotBlobs,
            affectedItemCount: deleteIds.count,
            snapshotBytes: snapshotBytes
        )
        return (metadata, blobRecords)
    }

    @MainActor
    private func scanMissingFileURLItems(storageDirectory: URL) async -> [Int64] {
        let fileURLType = NSPasteboard.PasteboardType.fileURL.rawValue
        let batchSize = 500

        var lastSeenID = Int64.max
        var missingIds: [Int64] = []
        missingIds.reserveCapacity(64)

        while true {
            let rows = await DeckSQLManager.shared.search(
                filter: (Col.type == fileURLType) && (Col.id < lastSeenID),
                order: [Col.id.desc],
                limit: batchSize,
                storageDirectory: storageDirectory
            )
            if rows.isEmpty { break }
            if let lastID = try? rows.last?.get(Col.id) {
                lastSeenID = lastID
            }

            let items = await DeckSQLManager.shared.mapRowsToClipboardItems(rows, loadFullData: false)
            // ClipboardItem is main-actor isolated; snapshot lightweight data on MainActor,
            // then do file existence checks off the main thread.
            let snapshots = items.compactMap { item -> (id: Int64, paths: [String])? in
                guard let id = item.id else { return nil }
                let paths = item.normalizedFilePaths
                guard !paths.isEmpty else { return nil }
                return (id, paths)
            }
            let ids = await Task.detached(priority: .utility) {
                snapshots.compactMap { snapshot in
                    let exists = snapshot.paths.contains { FileManager.default.fileExists(atPath: $0) }
                    return exists ? nil : snapshot.id
                }
            }.value
            missingIds.append(contentsOf: ids)

            if rows.count < batchSize { break }

            await Task.yield()
        }

        return missingIds
    }

    private func scanBrokenBlobRecords(blobBaseDirectory: URL) async -> [Int64] {
        let records = await DeckSQLManager.shared.fetchBlobRecords(
            storageDirectory: blobBaseDirectory.deletingLastPathComponent()
        )
        guard !records.isEmpty else { return [] }

        var broken: [Int64] = []
        broken.reserveCapacity(32)

        for rec in records {
            let storedURL = URL(fileURLWithPath: rec.blobPath)
            if FileManager.default.fileExists(atPath: storedURL.path) {
                continue
            }

            let filename = storedURL.lastPathComponent
            let expected = blobBaseDirectory.appendingPathComponent(filename)
            if !FileManager.default.fileExists(atPath: expected.path) {
                broken.append(rec.id)
            }
        }
        return broken
    }

    private struct CleanupResult: Sendable {
        let removedCount: Int
        let removedBytes: Int64
        let warnings: [String]
    }

    private func cleanupOrphanBlobs(blobBaseDirectory: URL) async -> CleanupResult {
        await Task.detached(priority: .utility) {
            let empty = CleanupResult(removedCount: 0, removedBytes: 0, warnings: [])
            let storageDirectory = blobBaseDirectory.deletingLastPathComponent()
            guard FileManager.default.fileExists(atPath: blobBaseDirectory.path),
                  FileManager.default.fileExists(atPath: storageDirectory.appendingPathComponent("Deck.sqlite3").path),
                  let lease = BlobStorage.LifecycleLease.acquire(
                    in: storageDirectory, operation: LOCK_EX | LOCK_NB
                  ) else { return empty }
            defer { withExtendedLifetime(lease) {} }

            guard let rootValues = try? blobBaseDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  rootValues.isDirectory == true, rootValues.isSymbolicLink == false else { return empty }
            let caseSensitive = BlobStorage.supportsCaseSensitiveNames(at: blobBaseDirectory)
            guard let referencedNames = try? DeckSQLManager.referencedBlobNames(
                in: lease.storageDirectory, caseSensitive: caseSensitive
            ) else {
                log.warn("Storage maintenance could not read blob references; skipping orphan cleanup")
                return empty
            }

            var removedCount = 0
            var removedBytes: Int64 = 0
            var warnings: [String] = []

            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isHiddenKey, .fileSizeKey]
            let contents = (try? FileManager.default.contentsOfDirectory(
                at: blobBaseDirectory,
                includingPropertiesForKeys: Array(keys)
            )) ?? []

            for fileURL in contents {
                guard let values = try? fileURL.resourceValues(forKeys: keys),
                      values.isRegularFile == true, values.isSymbolicLink == false else {
                    continue
                }
                let name = fileURL.lastPathComponent
                // A crash can leave a staging file behind. The exclusive lease excludes active writers.
                let hidden = name.hasPrefix(".") || values.isHidden == true
                guard !hidden || Self.isStagedBlobFilename(name) else { continue }
                if referencedNames.contains(BlobStorage.comparisonName(name, caseSensitive: caseSensitive)) { continue }

                let size = Int64(values.fileSize ?? 0)
                do {
                    try FileManager.default.removeItem(at: fileURL)
                    removedCount += 1
                    removedBytes += size
                } catch {
                    warnings.append(String(format: NSLocalizedString("删除孤儿 blob 失败：%@", comment: "Failed to delete orphan blob"), name))
                }
            }

            return CleanupResult(removedCount: removedCount, removedBytes: removedBytes, warnings: warnings)
        }.value
    }

    private nonisolated static func isStagedBlobFilename(_ name: String) -> Bool {
        guard let prefix = [".import-", ".restore-"].first(where: name.hasPrefix) else { return false }
        return UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
    }

    private func cleanupOldLogs() -> CleanupResult {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return CleanupResult(removedCount: 0, removedBytes: 0, warnings: [])
        }
        let logsDir = appSupport.appendingPathComponent("Deck/Logs", isDirectory: true)
        guard FileManager.default.fileExists(atPath: logsDir.path) else {
            return CleanupResult(removedCount: 0, removedBytes: 0, warnings: [])
        }

        let cutoff = Date().addingTimeInterval(-7 * 24 * 60 * 60)
        return Self.removeFiles(in: logsDir, olderThan: cutoff, allowedExtensions: ["log"])
    }

    private func cleanupCachesAndTemps() -> CleanupResult {
        var totalRemoved = 0
        var totalBytes: Int64 = 0
        var warnings: [String] = []

        // Update artifacts cache (safe to wipe)
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let updatesDir = caches.appendingPathComponent("Deck/Updates", isDirectory: true)
            let r = Self.removeAllContents(in: updatesDir)
            totalRemoved += r.removedCount
            totalBytes += r.removedBytes
            warnings.append(contentsOf: r.warnings)
        }

        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let exportTemp = appSupport.appendingPathComponent("Deck/ExportTemp", isDirectory: true)
            let r = Self.removeAllContents(in: exportTemp)
            totalRemoved += r.removedCount
            totalBytes += r.removedBytes
            warnings.append(contentsOf: r.warnings)
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("DeckDragExport", isDirectory: true)
        let cutoff = Date().addingTimeInterval(-60 * 60) // 1 hour
        let r = Self.removeFiles(in: tempDir, olderThan: cutoff, allowedExtensions: nil)
        totalRemoved += r.removedCount
        totalBytes += r.removedBytes
        warnings.append(contentsOf: r.warnings)

        return CleanupResult(removedCount: totalRemoved, removedBytes: totalBytes, warnings: warnings)
    }

    // MARK: - File Helpers

    private static func directorySize(at url: URL) -> Int64 {
        guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileAllocatedSizeKey, .totalFileAllocatedSizeKey]
        let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )
        var total: Int64 = 0
        while let fileURL = enumerator?.nextObject() as? URL {
            guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let values = try? fileURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey])
            if let s = values?.totalFileAllocatedSize ?? values?.fileAllocatedSize {
                total += Int64(s)
            }
        }
        return total
    }

    private static func fileSize(at url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            ?? (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64)
            ?? 0
    }

    private static func removeFiles(in directory: URL, olderThan cutoff: Date, allowedExtensions: [String]?) -> CleanupResult {
        guard FileManager.default.fileExists(atPath: directory.path) else {
            return CleanupResult(removedCount: 0, removedBytes: 0, warnings: [])
        }
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var removedCount = 0
        var removedBytes: Int64 = 0
        var warnings: [String] = []

        for url in contents {
            let values = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .contentModificationDateKey, .fileSizeKey
            ])
            guard values?.isRegularFile == true else { continue }

            if let allowedExtensions {
                let ext = url.pathExtension.lowercased()
                if !allowedExtensions.contains(ext) { continue }
            }

            let modDate = values?.contentModificationDate ?? Date.distantPast
            guard modDate < cutoff else { continue }

            let size = Int64(values?.fileSize ?? 0)
            do {
                try FileManager.default.removeItem(at: url)
                removedCount += 1
                removedBytes += size
            } catch {
                warnings.append(String(format: NSLocalizedString("删除文件失败：%@", comment: "Failed to remove file"), url.lastPathComponent))
            }
        }

        return CleanupResult(removedCount: removedCount, removedBytes: removedBytes, warnings: warnings)
    }

    private static func removeAllContents(in directory: URL) -> CleanupResult {
        guard FileManager.default.fileExists(atPath: directory.path) else {
            return CleanupResult(removedCount: 0, removedBytes: 0, warnings: [])
        }
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        var removedCount = 0
        var removedBytes: Int64 = 0
        var warnings: [String] = []

        for url in contents {
            let size = fileSize(at: url)
            do {
                try FileManager.default.removeItem(at: url)
                removedCount += 1
                removedBytes += size
            } catch {
                warnings.append(String(format: NSLocalizedString("清理缓存失败：%@", comment: "Failed to clear cache"), url.lastPathComponent))
            }
        }
        return CleanupResult(removedCount: removedCount, removedBytes: removedBytes, warnings: warnings)
    }

    // MARK: - Compression (Streaming)

    private enum TranscodeError: Error {
        case initFailed
        case processFailed
    }

    /// Streaming file encode/decode using Apple Compression.
    private static func transcodeFile(
        source: URL,
        destination: URL,
        operation: compression_stream_operation,
        algorithm: compression_algorithm
    ) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }

        if FileManager.default.fileExists(atPath: destination.path) {
            try? FileManager.default.removeItem(at: destination)
        }
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }

        let bufferSize = 64 * 1024
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        let srcBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer {
            dstBuffer.deallocate()
            srcBuffer.deallocate()
        }

        var stream = compression_stream(
            dst_ptr: dstBuffer,
            dst_size: bufferSize,
            src_ptr: UnsafePointer(srcBuffer),
            src_size: 0,
            state: nil
        )
        var status = compression_stream_init(&stream, operation, algorithm)
        guard status != COMPRESSION_STATUS_ERROR else { throw TranscodeError.initFailed }
        defer { compression_stream_destroy(&stream) }

        stream.dst_ptr = dstBuffer
        stream.dst_size = bufferSize
        stream.src_ptr = UnsafePointer(srcBuffer)
        stream.src_size = 0

        var done = false
        while !done {
            if stream.src_size == 0 {
                let chunk = try input.read(upToCount: bufferSize) ?? Data()
                if chunk.isEmpty {
                    status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                } else {
                    chunk.copyBytes(to: srcBuffer, count: chunk.count)
                    stream.src_ptr = UnsafePointer(srcBuffer)
                    stream.src_size = chunk.count
                    status = compression_stream_process(&stream, 0)
                }
            } else {
                status = compression_stream_process(&stream, 0)
            }

            switch status {
            case COMPRESSION_STATUS_OK, COMPRESSION_STATUS_END:
                let produced = bufferSize - stream.dst_size
                if produced > 0 {
                    let out = Data(bytes: dstBuffer, count: produced)
                    try output.write(contentsOf: out)
                    stream.dst_ptr = dstBuffer
                    stream.dst_size = bufferSize
                }
                if status == COMPRESSION_STATUS_END {
                    done = true
                }
            default:
                throw TranscodeError.processFailed
            }
        }
    }

    /// Heuristic: skip compressing obviously-incompressible blobs (already-compressed or encrypted).
    private static func shouldCompressBlob(at url: URL) -> Bool {
        // Encrypted blobs (.enc) are essentially random.
        if url.pathExtension.lowercased() == "enc" { return false }

        // Cheap magic sniff.
        guard let handle = try? FileHandle(forReadingFrom: url) else { return true }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 16)) ?? Data()

        // PNG
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return false }
        // JPEG
        if head.count >= 3, head[0] == 0xFF, head[1] == 0xD8, head[2] == 0xFF { return false }
        // GIF
        if let s = String(data: head.prefix(6), encoding: .ascii), s == "GIF87a" || s == "GIF89a" { return false }
        // PDF
        if let s = String(data: head.prefix(4), encoding: .ascii), s == "%PDF" { return false }
        // ZIP (also covers many container formats)
        if head.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return false }
        // WebP (RIFF....WEBP)
        if head.count >= 12,
           let riff = String(data: head.prefix(4), encoding: .ascii), riff == "RIFF",
           let webp = String(data: head[8..<12], encoding: .ascii), webp == "WEBP" {
            return false
        }
        return true
    }
}
