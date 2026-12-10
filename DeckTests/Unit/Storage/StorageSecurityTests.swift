// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import SQLite3
import Testing

@Suite("Storage security, rollback, WAL checkpoint, and backup verification")
struct StorageSecurityTests {
    private nonisolated final class FailingBlobsMoveFileManager: FileManager, @unchecked Sendable {
        let failingSourceName: String

        init(failingSourceName: String) {
            self.failingSourceName = failingSourceName
            super.init()
        }

        override func moveItem(at srcURL: URL, to dstURL: URL) throws {
            if srcURL.lastPathComponent == failingSourceName {
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
            }
            try super.moveItem(at: srcURL, to: dstURL)
        }
    }

    @Test("Staged commit restores live DB when moving Blobs fails (S01)")
    func stagedCommitRestoresLiveDBWhenBlobsMoveFails() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("deck-s01-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let liveDB = dir.appendingPathComponent("Deck.sqlite3")
        let stagedDB = dir.appendingPathComponent("Deck.sqlite3.staged")
        let liveBlobs = dir.appendingPathComponent("Blobs", isDirectory: true)
        let stagedBlobs = dir.appendingPathComponent("Blobs.staged", isDirectory: true)

        try Data("live-db-bytes".utf8).write(to: liveDB)
        try Data("staged-db-bytes".utf8).write(to: stagedDB)
        try FileManager.default.createDirectory(at: liveBlobs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stagedBlobs, withIntermediateDirectories: true)
        try Data("live-blob".utf8).write(to: liveBlobs.appendingPathComponent("item1"))

        let failingFM = FailingBlobsMoveFileManager(failingSourceName: "Blobs")
        #expect(throws: Error.self) {
            try StorageSecurityHelpers.commitStagedDatabaseAndBlobSnapshot(
                databaseURL: liveDB,
                stagedDatabaseURL: stagedDB,
                blobsURL: liveBlobs,
                stagedBlobsURL: stagedBlobs,
                removeExistingBlobsIfNoStage: false,
                fileManager: failingFM
            )
        }

        // The live DB must be restored intact rather than orphaned in a hidden rollback file.
        #expect(FileManager.default.fileExists(atPath: liveDB.path))
        #expect(try Data(contentsOf: liveDB) == Data("live-db-bytes".utf8))
        #expect(FileManager.default.fileExists(atPath: liveBlobs.appendingPathComponent("item1").path))
    }

    @Test("Backup integrity verifier rejects truncated or garbage files and accepts healthy DBs (S10)")
    func backupIntegrityVerification() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("deck-s10-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let garbage = dir.appendingPathComponent("corrupt.sqlite3")
        try Data("this is definitely not a sqlite database".utf8).write(to: garbage)
        #expect(!SQLiteIntegrity.isValidBackup(at: garbage, isDerived: { $0.hasPrefix("ClipboardHistory_embedding_vec") }))

        let empty = dir.appendingPathComponent("empty.sqlite3")
        var emptyHandle: OpaquePointer?
        #expect(sqlite3_open(empty.path, &emptyHandle) == SQLITE_OK)
        sqlite3_close(emptyHandle)
        #expect(!SQLiteIntegrity.isValidBackup(at: empty, isDerived: { $0.hasPrefix("ClipboardHistory_embedding_vec") }))

        let healthy = dir.appendingPathComponent("healthy.sqlite3")
        var handle: OpaquePointer?
        #expect(sqlite3_open(healthy.path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        try SQLiteIntegrity.exec(handle!, "CREATE TABLE ClipboardHistory (id INTEGER PRIMARY KEY, text TEXT)")
        try SQLiteIntegrity.exec(handle!, "INSERT INTO ClipboardHistory (id, text) VALUES (1, 'ok')")
        sqlite3_close(handle)
        handle = nil

        #expect(SQLiteIntegrity.isValidBackup(at: healthy, isDerived: { $0.hasPrefix("ClipboardHistory_embedding_vec") }))
    }

    @Test("WAL checkpoint fails when a reader holds an active snapshot and succeeds once released (S08)")
    func walCheckpointDetectsBusyReader() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("deck-s08-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("Deck.sqlite3")
        var writer: OpaquePointer?
        var reader: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &writer) == SQLITE_OK)
        defer {
            if let reader { sqlite3_close(reader) }
            if let writer { sqlite3_close(writer) }
        }

        try SQLiteIntegrity.exec(writer!, "PRAGMA journal_mode = WAL")
        try SQLiteIntegrity.exec(writer!, "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT)")
        try SQLiteIntegrity.exec(writer!, "INSERT INTO t VALUES (1, 'a')")

        #expect(sqlite3_open(dbURL.path, &reader) == SQLITE_OK)
        // Pin an older WAL snapshot on the reader so TRUNCATE cannot complete.
        try SQLiteIntegrity.exec(reader!, "BEGIN")
        _ = try SQLiteIntegrity.strings(reader!, "SELECT count(*) FROM t")
        try SQLiteIntegrity.exec(writer!, "INSERT INTO t VALUES (2, 'b')")

        #expect(!StorageSecurityHelpers.checkpointWAL(at: dbURL.path))

        try SQLiteIntegrity.exec(reader!, "COMMIT")
        sqlite3_close(reader)
        reader = nil

        // With reader released and writer still open, TRUNCATE must succeed cleanly.
        #expect(StorageSecurityHelpers.checkpointWAL(at: dbURL.path))

        sqlite3_close(writer)
        writer = nil

        // After all connections close (WAL removed), checkpoint remains cleanly true.
        #expect(StorageSecurityHelpers.checkpointWAL(at: dbURL.path))
    }

    @Test("Prefix-safe blob path rewriter handles SQL wildcards and rejects non-prefix matches (S06)")
    func blobPathRewriteIsPrefixSafe() {
        let oldBase = "/tmp/100%_test/Deck/Blobs"
        let newBase = "/tmp/dest/Deck/Blobs"

        #expect(
            StorageSecurityHelpers.rewriteBlobPath(
                "/tmp/100%_test/Deck/Blobs/abc.enc",
                oldBlobsPath: oldBase,
                newBlobsPath: newBase
            ) == "/tmp/dest/Deck/Blobs/abc.enc"
        )
        #expect(
            StorageSecurityHelpers.rewriteBlobPath(
                "/tmp/100X_test/Deck/Blobs/abc.enc",
                oldBlobsPath: oldBase,
                newBlobsPath: newBase
            ) == nil
        )
        #expect(
            StorageSecurityHelpers.rewriteBlobPath(
                "/other/tmp/100%_test/Deck/Blobs/abc.enc",
                oldBlobsPath: oldBase,
                newBlobsPath: newBase
            ) == nil
        )
        #expect(
            StorageSecurityHelpers.rewriteBlobPath(
                "/tmp/100%_test/Deck/BlobsExtra/abc.enc",
                oldBlobsPath: oldBase,
                newBlobsPath: newBase
            ) == nil
        )
    }

    @Test("Embedding text_hash encryption hides deterministic SHA-256 and supports 1.4.7 fallback (S12)")
    func encryptedTextHashRoundTripAndLegacyFallback() {
        let keyA = SymmetricKey(size: .bits256)
        let keyB = SymmetricKey(size: .bits256)
        let plainHash = "a1b2c3d4e5f6"

        let enc1 = StorageSecurityHelpers.encodeTextHash(plainHash, using: keyA)
        let enc2 = StorageSecurityHelpers.encodeTextHash(plainHash, using: keyA)
        #expect(enc1 != nil && enc2 != nil)
        #expect(enc1!.hasPrefix("enc:"))
        // Distinct random AES-GCM nonces prevent offline equality correlation.
        #expect(enc1 != enc2)
        #expect(!enc1!.contains(plainHash))
        #expect(StorageSecurityHelpers.decodeStoredTextHash(enc1!, key: keyA) == plainHash)
        #expect(StorageSecurityHelpers.decodeStoredTextHash(enc1!, key: keyB) == nil)
        #expect(StorageSecurityHelpers.decodeStoredTextHash(enc1!, key: nil) == nil)
        // Legacy 1.4.7 unprefixed plaintext hashes remain readable on upgrade.
        #expect(StorageSecurityHelpers.decodeStoredTextHash(plainHash, key: keyA) == plainHash)
    }
}
