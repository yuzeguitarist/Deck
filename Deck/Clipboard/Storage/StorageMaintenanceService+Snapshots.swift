// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Compression
import CryptoKit
import Foundation
@preconcurrency import SQLite

extension StorageMaintenanceService {
    // MARK: - Snapshot Management

    func setActiveSnapshot(_ snapshot: SnapshotMetadata) {
        let previous = cachedSnapshot
        cachedSnapshot = snapshot

        // The new snapshot is on disk and the deletion transaction has committed.
        if let previous, previous.id != snapshot.id {
            let previousDir = URL(fileURLWithPath: previous.snapshotDirectory, isDirectory: true)
            try? FileManager.default.removeItem(at: previousDir)
            removeReceivedFiles(of: previous)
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

    func resumeSnapshotExpiry() {
        guard let snapshot = cachedSnapshot else { return }
        if snapshot.expiresAt <= Date() {
            clearSnapshotAndDeleteFiles(snapshot)
        } else {
            scheduleExpiry(for: snapshot)
        }
    }

    func cleanupExpiredSnapshotIfNeeded(defaultsKey: String) async {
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

    func clearSnapshotAndDeleteFiles(_ snapshot: SnapshotMetadata) {
        expiryTask?.cancel()
        expiryTask = nil

        let snapshotDir = URL(fileURLWithPath: snapshot.snapshotDirectory, isDirectory: true)
        try? FileManager.default.removeItem(at: snapshotDir)
        cachedSnapshot = nil
        UserDefaults.standard.removeObject(forKey: snapshotDefaultsKey)
        removeReceivedFiles(of: snapshot)
    }

    /// Immediately removes any active or leftover maintenance rollback snapshots (S04/S09),
    /// coordinating safely with any in-flight maintenance or rollback so active files are never yanked mid-restore.
    func invalidateActiveSnapshot() async {
        snapshotInvalidationGeneration &+= 1
        expiryTask?.cancel()
        expiryTask = nil

        if isRunning {
            pendingSnapshotInvalidation = true
            let activeIds = Set([stagedSnapshotId, activeRollbackSnapshotId].compactMap { $0 })
            if let snapshot = cachedSnapshot, !activeIds.contains(snapshot.id) {
                clearSnapshotAndDeleteFiles(snapshot)
            } else {
                UserDefaults.standard.removeObject(forKey: snapshotDefaultsKey)
            }
            let storagePath = await MainActor.run { DeckSQLManager.shared.getStorageDirectory() }
            let root = URL(fileURLWithPath: storagePath, isDirectory: true)
                .appendingPathComponent("MaintenanceSnapshots", isDirectory: true)
            let contents = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            for entry in contents where !activeIds.contains(entry.lastPathComponent) {
                try? FileManager.default.removeItem(at: entry)
            }
            return
        }

        await removeAllMaintenanceSnapshots()
    }

    func flushPendingSnapshotInvalidation() async {
        guard pendingSnapshotInvalidation, !isRunning else { return }
        pendingSnapshotInvalidation = false
        await removeAllMaintenanceSnapshots()
    }

    private func removeAllMaintenanceSnapshots() async {
        if let snapshot = cachedSnapshot {
            clearSnapshotAndDeleteFiles(snapshot)
        } else {
            UserDefaults.standard.removeObject(forKey: snapshotDefaultsKey)
        }

        let storagePath = await MainActor.run { DeckSQLManager.shared.getStorageDirectory() }
        let root = URL(fileURLWithPath: storagePath, isDirectory: true)
            .appendingPathComponent("MaintenanceSnapshots", isDirectory: true)
        if FileManager.default.fileExists(atPath: root.path) {
            try? FileManager.default.removeItem(at: root)
        }
    }

    /// Inspects a legacy pre-1.4.8 snapshot SQLite file (where `isEncrypted` metadata was absent)
    /// and verifies both flags AND actual payload/blob encryption before allowing restoration.
    static func snapshotDatabaseMatchesSecurityMode(
        atPath path: String,
        blobs: [SnapshotBlob],
        expectedEncrypted: Bool,
        key: SymmetricKey?
    ) -> Bool {
        if expectedEncrypted {
            guard blobs.allSatisfy({ $0.filename.hasSuffix(".enc") }) else { return false }
        } else {
            guard blobs.allSatisfy({ !$0.filename.hasSuffix(".enc") }) else { return false }
        }

        guard let db = try? Connection(path, readonly: true) else { return false }
        let expected = expectedEncrypted ? 1 : 0
        do {
            let mismatch = try db.scalar(
                "SELECT EXISTS(SELECT 1 FROM ClipboardHistory WHERE COALESCE(is_encrypted, 0) != ? LIMIT 1)",
                expected
            ) as? Int64
            guard mismatch == 0 else { return false }

            // When Security Mode is enabled, do not trust `is_encrypted = 1` alone on legacy pre-1.4.8 rows
            // (which could carry plaintext under the encrypted flag); verify payloads actually decrypt with the key.
            if expectedEncrypted {
                guard let key else { return false }
                let stmt = try db.prepare("SELECT data, search_text FROM ClipboardHistory")
                while let row = try stmt.failableNext() {
                    if let rawBlob = row[0] as? SQLite.Blob, !rawBlob.bytes.isEmpty {
                        let data = Data(rawBlob.bytes)
                        guard SecurityService.decryptWithKeySilently(data, using: key) != nil else {
                            return false
                        }
                    }
                    if let rawSearch = row[1] as? String, !rawSearch.isEmpty {
                        guard let cipher = Data(base64Encoded: rawSearch),
                              SecurityService.decryptWithKeySilently(cipher, using: key) != nil else {
                            return false
                        }
                    }
                }
            }
            return true
        } catch {
            return false
        }
    }

    /// Once the deletion can no longer be undone, the files from other devices of the clips that it deleted go,
    /// unless they are back in the history.
    private func removeReceivedFiles(of snapshot: SnapshotMetadata) {
        guard let ids = snapshot.receivedClipIDs, !ids.isEmpty else { return }
        Task(priority: .utility) { await DeckSQLManager.shared.removeReceivedFiles(of: ids) }
    }

    static func loadSnapshotFromDefaults(key: String) -> SnapshotMetadata? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        do {
            return try JSONDecoder().decode(SnapshotMetadata.self, from: data)
        } catch {
            return nil
        }
    }

    // MARK: - Core Steps

    func createSnapshot(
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

        let isEncrypted = await MainActor.run { DeckUserDefaults.securityModeEnabled }
        let metadata = SnapshotMetadata(
            id: snapshotDir.lastPathComponent,
            createdAt: createdAt,
            expiresAt: expiresAt,
            snapshotDirectory: snapshotDir.path,
            snapshotDBFilename: dbFilename,
            snapshotDBCompressed: dbCompressed,
            blobs: snapshotBlobs,
            affectedItemCount: deleteIds.count,
            snapshotBytes: snapshotBytes,
            receivedClipIDs: await DeckSQLManager.shared.fileClipIDs(rows: deleteIds),
            isEncrypted: isEncrypted
        )
        return (metadata, blobRecords)
    }
}
