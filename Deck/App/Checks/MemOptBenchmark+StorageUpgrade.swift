// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import CryptoKit
import Foundation
@preconcurrency import SQLite

extension MemOptBenchmark {
    static func checkStorageUpgrade(manager: DeckSQLManager, storage: String) async throws {
        let previousBackupSetting = MemOptIsolation.isRecoveryBackupEnabled
        let previousMode = MemOptIsolation.isProtected
        defer {
            MemOptIsolation.isRecoveryBackupEnabled = previousBackupSetting
            MemOptIsolation.isProtected = previousMode
        }
        MemOptIsolation.isRecoveryBackupEnabled = true

        let oldBytes = Data("before recovery backup".utf8)
        let old = ClipboardItem(
            pasteboardType: .string, data: oldBytes, previewData: nil, timestamp: 1,
            appPath: "", appName: "", searchText: String(decoding: oldBytes, as: UTF8.self),
            contentLength: oldBytes.count, uniqueId: "before-backup", itemType: .text
        )
        let oldId = await manager.insert(item: old, scheduleSemanticEmbedding: false)
        guard oldId > 0 else { throw BenchError("failed to seed old history") }
        manager.createDatabaseRecoveryBackupNow(synchronous: true)
        let backupURL = URL(fileURLWithPath: manager.getDatabaseRecoveryBackupPath())
        guard FileManager.default.fileExists(atPath: backupURL.path),
              let key = SecurityService.shared.getOrCreateEncryptionKey() else {
            throw BenchError("missing recovery backup or isolated key")
        }
        let originalBackup = try Data(contentsOf: backupURL)

        MemOptIsolation.isProtected = true
        guard await manager.migrateEncryption(encrypt: true) else {
            throw BenchError("failed to encrypt live history")
        }
        let attachment = Data(repeating: 0x5C, count: Const.largeBlobThreshold + 1)
        let newer = ClipboardItem(
            pasteboardType: .png, data: attachment, previewData: Data([1]), timestamp: 2,
            appPath: "", appName: "", searchText: "", contentLength: attachment.count,
            uniqueId: "after-backup", itemType: .image
        )
        let newerId = await manager.insert(item: newer, scheduleSemanticEmbedding: false)
        guard newerId > oldId else { throw BenchError("failed to seed later attachment") }

        let history = Table("ClipboardHistory")
        let liveDBPath = manager.databasePaths(for: manager.getStorageDirectory()).dbPath
        let abandonedStage = URL(fileURLWithPath: liveDBPath + ".restore")
        try originalBackup.write(to: abandonedStage)
        guard manager.reinitialize(), !FileManager.default.fileExists(atPath: abandonedStage.path) else {
            throw BenchError("an interrupted restore left staging data after reopening")
        }
        let databaseURL = URL(fileURLWithPath: liveDBPath)
        let storageDirectory = databaseURL.deletingLastPathComponent()
        let stagedBlobs = storageDirectory.appendingPathComponent("Blobs.restore", isDirectory: true)
        let rollbackDB = storageDirectory.appendingPathComponent(".Deck.sqlite3.rollback-check")
        try originalBackup.write(to: rollbackDB)
        try FileManager.default.createDirectory(at: stagedBlobs, withIntermediateDirectories: false)
        guard !manager.reinitialize(),
              FileManager.default.fileExists(atPath: stagedBlobs.path),
              FileManager.default.fileExists(atPath: rollbackDB.path) else {
            throw BenchError("startup discarded an interrupted database and blob swap")
        }
        try FileManager.default.removeItem(at: stagedBlobs)
        try FileManager.default.removeItem(at: rollbackDB)
        guard manager.reinitialize() else { throw BenchError("live history did not reopen after the swap fixture was cleared") }

        do {
            let incompleteBackup = try Connection(backupURL.path)
            let missingBlob = backupURL.deletingLastPathComponent().appendingPathComponent("Blobs/missing").path
            try incompleteBackup.run(history.update(Col.blobPath <- missingBlob))
        }
        guard !manager.restoreDatabaseRecoveryBackupNow() else {
            throw BenchError("restore accepted a backup with a missing attachment")
        }
        try manager.syncOnDBQueue {
            guard let db = manager.db,
                  let row = try db.pluck(history.filter(Col.uniqueId == newer.uniqueId)),
                  try row.get(Col.isEncrypted) else {
                throw BenchError("failed restore displaced the encrypted live history")
            }
        }

        manager.createDatabaseRecoveryBackupNow(synchronous: true)
        do {
            let relocatedBackup = try Connection(backupURL.path)
            let newerRow = history.filter(Col.uniqueId == newer.uniqueId)
            guard let row = try relocatedBackup.pluck(newerRow), let path = try row.get(Col.blobPath) else {
                throw BenchError("backup did not contain its attachment reference")
            }
            let previousRoot = storageDirectory.appendingPathComponent("Previous Location/Blobs", isDirectory: true)
            let previousPath = previousRoot.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent).path
            try relocatedBackup.run(newerRow.update(Col.blobPath <- previousPath))
        }
        guard manager.restoreDatabaseRecoveryBackupNow() else {
            throw BenchError("valid encrypted backup from a previous storage root did not restore")
        }
        try originalBackup.write(to: backupURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: backupURL.path)
        let encryptedBlobsBackup = URL(fileURLWithPath: manager.recoveryBlobsBackupPath(for: backupURL.path))
        try FileManager.default.removeItem(at: encryptedBlobsBackup)
        guard manager.restoreDatabaseRecoveryBackupNow() else {
            throw BenchError("plaintext backup did not normalize before restore")
        }
        let sourceMode = try FileManager.default.attributesOfItem(atPath: backupURL.path)[.posixPermissions] as? NSNumber
        guard sourceMode?.intValue == 0o400, try Data(contentsOf: backupURL) == originalBackup else {
            throw BenchError("normalizing the recovery stage changed the source backup")
        }
        try manager.syncOnDBQueue {
            guard let db = manager.db,
                  let row = try db.pluck(history.filter(Col.uniqueId == old.uniqueId)),
                  try row.get(Col.isEncrypted),
                  SecurityService.decryptWithKeySilently(try row.get(Col.data), using: key) == oldBytes,
                  try db.pluck(history.filter(Col.uniqueId == newer.uniqueId)) == nil else {
                throw BenchError("restored history is not the expected encrypted backup")
            }
        }
        let recovered = URL(fileURLWithPath: manager.getStorageDirectory(), isDirectory: true)
            .appendingPathComponent("Recovered", isDirectory: true)
        let copies = try FileManager.default.contentsOfDirectory(at: recovered, includingPropertiesForKeys: nil)
        guard copies.count == 2 else { throw BenchError("displaced history was not kept for both restores") }
        for copy in copies {
            let displaced = try Connection(copy.appendingPathComponent("Deck.sqlite3").path, readonly: true)
            guard let row = try displaced.pluck(history.filter(Col.uniqueId == newer.uniqueId)),
                  try row.get(Col.isEncrypted), let originalPath = try row.get(Col.blobPath) else {
                throw BenchError("displaced history is missing the later attachment reference")
            }
            let savedBlob = copy.appendingPathComponent("Blobs", isDirectory: true)
                .appendingPathComponent(URL(fileURLWithPath: originalPath).lastPathComponent)
            let savedBytes = try Data(contentsOf: savedBlob)
            guard SecurityService.decryptWithKeySilently(savedBytes, using: key) == attachment else {
                throw BenchError("displaced attachment did not round-trip")
            }
        }

        let fm = FileManager.default
        let liveBlobs = storageDirectory.appendingPathComponent("Blobs", isDirectory: true)
        let orphan = liveBlobs.appendingPathComponent("startup-preserve.enc")
        guard let encryptedAttachment = SecurityService.encryptWithKey(attachment, using: key) else {
            throw BenchError("failed to encrypt the startup fixture")
        }
        try encryptedAttachment.write(to: orphan)
        manager.syncOnDBQueue {
            manager.closeReadOnlyDatabase()
            manager.finalizeCachedStatements()
            manager.db = nil
            manager.table = nil
        }
        try fm.moveItem(at: databaseURL, to: URL(fileURLWithPath: storage).appendingPathComponent("disconnected.sqlite3"))
        guard manager.reinitialize(), !fm.fileExists(atPath: orphan.path) else {
            throw BenchError("startup recovery did not use the prepared backup")
        }
        let startupCopies = try fm.contentsOfDirectory(at: recovered, includingPropertiesForKeys: nil)
        guard startupCopies.count == 3, startupCopies.contains(where: {
            (try? Data(contentsOf: $0.appendingPathComponent("Blobs/startup-preserve.enc"))) == encryptedAttachment
        }) else { throw BenchError("startup recovery lost an attachment with no live database") }

        try checkLegacyTemplates(in: URL(fileURLWithPath: storage, isDirectory: true), using: key)
        print("MEMOPT_STORAGE_UPGRADE_OK")
    }

    private static func checkLegacyTemplates(in directory: URL, using key: SymmetricKey) throws {
        let root = directory.appendingPathComponent("TemplateItems", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let store = TemplatePayloadStore(rootDirectory: root)
        let libraryId = UUID()
        let contents = Data("legacy template body".utf8)
        let preview = Data([0xC0, 0xFF, 0xEE])
        let fallback = "legacy search text"
        let indices = (0...5).map { offset in
            TemplateItemIndex(
                id: UUID(), libraryId: libraryId, uniqueId: "legacy-template-\(offset)",
                pasteboardTypeRaw: PasteboardType.string.rawValue,
                searchText: offset < 4 ? fallback : "", contentLength: contents.count,
                itemTypeRaw: ClipItemType.text.rawValue, addedAt: 1, sortOrder: offset
            )
        }
        let legacy = Array(indices.prefix(3))
        for (index, item) in legacy.enumerated() {
            let file = root.appendingPathComponent(item.id.uuidString)
            let data = index == 0 ? contents : SecurityService.encryptWithKey(contents, using: key)
            let previewData = index == 1 ? SecurityService.encryptWithKey(preview, using: key) : preview
            guard let data, let previewData else { throw BenchError("failed to encrypt 1.4.7 fixture") }
            try data.write(to: file.appendingPathExtension("data"))
            try previewData.write(to: file.appendingPathExtension("preview"))
        }
        let orphan = indices[3]
        let orphanFiles = root.appendingPathComponent(orphan.id.uuidString)
        try preview.write(to: orphanFiles.appendingPathExtension("preview"))
        let redacted = indices[4]
        do {
            let previousMode = MemOptIsolation.isProtected
            defer { MemOptIsolation.isProtected = previousMode }
            MemOptIsolation.isProtected = false
            try store.savePayload(for: redacted.id, data: contents, previewData: preview, searchText: fallback)
        }
        let candidates = store.encryptedUpgradeCandidates(in: indices)
        guard candidates == Array(indices.dropLast()),
              let initialTexts = store.migrateAll(encrypt: true, using: key, indices: candidates),
              store.hasPendingMigration() else { throw BenchError("legacy template conversion did not stage") }
        // Reopening with the marker still on disk must recover the same data and metadata.
        let reopenedStore = TemplatePayloadStore(rootDirectory: root)
        guard let texts = reopenedStore.migrateAll(encrypt: true, using: key, indices: indices),
              texts == initialTexts, reopenedStore.hasPendingMigration() else {
            throw BenchError("interrupted template migration did not reconcile")
        }
        store.clearPendingMigrationMarker()
        for item in legacy + [redacted] {
            let file = root.appendingPathComponent(item.id.uuidString)
            guard texts[item.id] == fallback,
                  let result = store.loadPayload(for: item.id, decryptionKey: key, useSecurityModeDefault: false),
                  result.data == contents, result.previewData == preview, result.searchText == fallback,
                  !FileManager.default.fileExists(atPath: file.appendingPathExtension("data").path),
                  !FileManager.default.fileExists(atPath: file.appendingPathExtension("preview").path) else {
                throw BenchError("legacy template conversion lost data or kept split files")
            }
        }
        let orphanMeta = try Data(contentsOf: orphanFiles.appendingPathExtension("meta"))
        guard texts[orphan.id] == fallback,
              orphanMeta.starts(with: Data([0x44, 0x43, 0x4B, 0x54, 0x01])),
              SecurityService.decryptWithKeySilently(Data(orphanMeta.dropFirst(5)), using: key) == Data(fallback.utf8),
              store.loadPayload(for: orphan.id, decryptionKey: key, useSecurityModeDefault: false) == nil,
              texts[indices[5].id] == nil,
              !store.hasPendingMigration() else { throw BenchError("missing template was marked as migrated") }
        try contents.write(to: orphanFiles.appendingPathExtension("data"))
        guard let recovered = store.loadPayload(for: orphan.id, decryptionKey: key, useSecurityModeDefault: false),
              recovered.data == contents, recovered.previewData == preview, recovered.searchText == fallback else {
            throw BenchError("reappearing template body could not use its preserved metadata")
        }
    }
}
#endif
