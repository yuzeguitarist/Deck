// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import SQLite3

/// Pure, testable storage security helpers shared by the app and unit tests (S01, S06, S08, S12).
nonisolated enum StorageSecurityHelpers {
    static let encryptedTextHashPrefix = "enc:"

    /// Encrypts an embedding `text_hash` using AES-256-GCM with an explicit `enc:` marker (S12).
    static func encodeTextHash(_ textHash: String, using key: SymmetricKey) -> String? {
        guard let combined = try? AES.GCM.seal(Data(textHash.utf8), using: key).combined else {
            return nil
        }
        return encryptedTextHashPrefix + combined.base64EncodedString()
    }

    /// Decodes a stored `text_hash`. Unprefixed values are treated as legacy 1.4.7 plaintext hashes;
    /// `enc:` values must authenticate under `key`.
    static func decodeStoredTextHash(_ stored: String, key: SymmetricKey?) -> String? {
        guard stored.hasPrefix(encryptedTextHashPrefix) else { return stored }
        guard let key else { return nil }
        let encoded = String(stored.dropFirst(encryptedTextHashPrefix.count))
        guard let cipher = Data(base64Encoded: encoded),
              let box = try? AES.GCM.SealedBox(combined: cipher),
              let plain = try? AES.GCM.open(box, using: key) else {
            return nil
        }
        return String(data: plain, encoding: .utf8)
    }

    /// Prefix-only rewrite for `ClipboardHistory.blob_path` during storage relocation (S06/S08).
    /// Returns `nil` when `path` is not rooted under `oldBlobsPath`.
    static func rewriteBlobPath(_ path: String, oldBlobsPath: String, newBlobsPath: String) -> String? {
        let normalizedOld = oldBlobsPath.hasSuffix("/") ? String(oldBlobsPath.dropLast()) : oldBlobsPath
        let normalizedNew = newBlobsPath.hasSuffix("/") ? String(newBlobsPath.dropLast()) : newBlobsPath
        guard !normalizedOld.isEmpty else { return nil }
        if path == normalizedOld {
            return normalizedNew
        }
        let prefix = normalizedOld + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return normalizedNew + String(path.dropFirst(normalizedOld.count))
    }

    /// Runs `PRAGMA wal_checkpoint(TRUNCATE)` and succeeds only when SQLite reports `busy == 0`
    /// and every WAL frame has been checkpointed (S08).
    static func checkpointWAL(at dbPath: String) -> Bool {
        var handle: OpaquePointer?
        let openRC = sqlite3_open_v2(dbPath, &handle, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(handle) }
        guard openRC == SQLITE_OK, let handle else { return false }

        // Use PRAGMA wal_checkpoint(TRUNCATE) rather than bare sqlite3_wal_checkpoint_v2
        // on a brand-new connection so SQLite attaches the WAL pager before checkpointing.
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "PRAGMA wal_checkpoint(TRUNCATE)", -1, &stmt, nil) == SQLITE_OK,
              let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_count(stmt) >= 3 else {
            return false
        }

        let busy = sqlite3_column_int(stmt, 0)
        let logFrames = sqlite3_column_int(stmt, 1)
        let checkpointedFrames = sqlite3_column_int(stmt, 2)
        guard busy == 0 else { return false }
        if logFrames < 0 || checkpointedFrames < 0 {
            let walPath = dbPath + "-wal"
            guard FileManager.default.fileExists(atPath: walPath) else {
                return true
            }
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: walPath),
                  let size = (attrs[.size] as? NSNumber)?.int64Value else {
                return false
            }
            return size == 0
        }
        return logFrames == 0 || checkpointedFrames >= logFrames
    }

    /// Atomically swaps staged database and blob directories onto live destinations, rolling back
    /// EVERY moved live target if any step fails (including failures moving `blobsURL` after moving `databaseURL`) (S01).
    static func commitStagedDatabaseAndBlobSnapshot(
        databaseURL: URL,
        stagedDatabaseURL: URL,
        blobsURL: URL,
        stagedBlobsURL: URL?,
        removeExistingBlobsIfNoStage: Bool,
        preserveReplacedIn preservationURL: URL? = nil,
        fileManager: FileManager = .default
    ) throws {
        let parentURL = databaseURL.deletingLastPathComponent()
        let databaseRollbackURL = parentURL.appendingPathComponent(".\(databaseURL.lastPathComponent).rollback-\(UUID().uuidString)")
        let blobsRollbackURL = parentURL.appendingPathComponent(".\(blobsURL.lastPathComponent).rollback-\(UUID().uuidString)")
        let shouldTouchBlobs = stagedBlobsURL != nil || removeExistingBlobsIfNoStage
        var hasDatabaseRollback = false
        var hasBlobsRollback = false
        var replacedDatabase = false
        var replacedBlobs = false
        var preservedDatabaseURL: URL?
        var preservedBlobsURL: URL?

        if fileManager.fileExists(atPath: databaseRollbackURL.path) {
            try fileManager.removeItem(at: databaseRollbackURL)
        }
        if fileManager.fileExists(atPath: blobsRollbackURL.path) {
            try fileManager.removeItem(at: blobsRollbackURL)
        }

        do {
            if fileManager.fileExists(atPath: databaseURL.path) {
                try fileManager.moveItem(at: databaseURL, to: databaseRollbackURL)
                hasDatabaseRollback = true
            }
            if shouldTouchBlobs, fileManager.fileExists(atPath: blobsURL.path) {
                try fileManager.moveItem(at: blobsURL, to: blobsRollbackURL)
                hasBlobsRollback = true
            }

            try fileManager.moveItem(at: stagedDatabaseURL, to: databaseURL)
            replacedDatabase = true
            if let stagedBlobsURL {
                try fileManager.moveItem(at: stagedBlobsURL, to: blobsURL)
                replacedBlobs = true
            }
            if let preservationURL {
                if hasDatabaseRollback {
                    let target = preservationURL.appendingPathComponent(databaseURL.lastPathComponent)
                    try fileManager.moveItem(at: databaseRollbackURL, to: target)
                    preservedDatabaseURL = target
                }
                if hasBlobsRollback {
                    let target = preservationURL.appendingPathComponent(blobsURL.lastPathComponent)
                    try fileManager.moveItem(at: blobsRollbackURL, to: target)
                    preservedBlobsURL = target
                }
            } else {
                if hasDatabaseRollback, fileManager.fileExists(atPath: databaseRollbackURL.path) {
                    try? fileManager.removeItem(at: databaseRollbackURL)
                }
                if hasBlobsRollback, fileManager.fileExists(atPath: blobsRollbackURL.path) {
                    try? fileManager.removeItem(at: blobsRollbackURL)
                }
            }
        } catch {
            if let preservedBlobsURL, fileManager.fileExists(atPath: preservedBlobsURL.path) {
                try? fileManager.moveItem(at: preservedBlobsURL, to: blobsRollbackURL)
            }
            if let preservedDatabaseURL, fileManager.fileExists(atPath: preservedDatabaseURL.path) {
                try? fileManager.moveItem(at: preservedDatabaseURL, to: databaseRollbackURL)
            }
            if replacedBlobs, fileManager.fileExists(atPath: blobsURL.path) {
                try? fileManager.removeItem(at: blobsURL)
            }
            if replacedDatabase, fileManager.fileExists(atPath: databaseURL.path) {
                try? fileManager.removeItem(at: databaseURL)
            }
            if hasDatabaseRollback, fileManager.fileExists(atPath: databaseRollbackURL.path) {
                try? fileManager.moveItem(at: databaseRollbackURL, to: databaseURL)
            }
            if hasBlobsRollback, fileManager.fileExists(atPath: blobsRollbackURL.path) {
                try? fileManager.moveItem(at: blobsRollbackURL, to: blobsURL)
            }
            throw error
        }
    }
}
