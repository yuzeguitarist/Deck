// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import DeckSync
import Foundation
import SQLite3

/// The file that the replica is in, beside the history.
nonisolated struct ReplicaFile: Sendable {
    private static let identityKey = "mac.identity"

    let directory: String

    var path: String { (directory as NSString).appendingPathComponent("Sync.sqlite") }

    /// - Parameter isProtected: Whether what is stored has to be encrypted with the key of the
    ///   history. A file that is stored in the other way is converted first.
    @concurrent
    func open(device: UInt64, isProtected: Bool, committed: @escaping @Sendable ([Replica.Change]) -> Void) async throws -> Replica {
        let protection = Self.protection()
        // macOS may ask the person now. This suspends, and what reads the file later finds the answer.
        if isProtected { _ = try await SecurityService.historyKey.load().get() }
        if FileManager.default.fileExists(atPath: path) {
            do {
                try Replica.convert(path, isProtected: isProtected, with: protection)
            } catch let error where Self.isUnusable(error) {
                // Without its key the file is worth nothing. iCloud and the history have everything.
                await log.error("The sync file is made anew: \(error)")
                remove()
            }
        }
        return try Replica(path: path, device: device, protection: isProtected ? protection : nil, committed: committed)
    }

    /// Whether the file can never be read again: the Keychain has no key for it, it was sealed with another
    /// one, or it is damaged. Other problems, such as a busy file or a Keychain that cannot be read now, may go
    /// away: opening fails and is tried again later.
    private static func isUnusable(_ error: any Error) -> Bool {
        if error is MissingKey || error is CryptoKitError { return true }
        guard let error = error as? DatabaseError else { return false }
        let primary = error.code & 0xFF
        return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB
    }

    func remove() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
    }

    /// Copies the file to another folder, where the history is now.
    func copy(to other: ReplicaFile, from replica: Replica) async throws {
        other.remove()
        let target = other.path.replacingOccurrences(of: "'", with: "''")
        try await replica.read { try $0.execute("VACUUM INTO '\(target)'") }
    }

    /// Tells this file from one that was made anew.
    static func identity(of replica: Replica) async throws -> String {
        if let known = try await replica.state(identityKey) { return String(decoding: known, as: UTF8.self) }
        let identity = UUID().uuidString
        try await replica.setState(identityKey, Data(identity.utf8))
        return identity
    }

    // MARK: Protection

    private static func protection() -> Replica.Protection {
        Replica.Protection(
            seal: { data in try AES.GCM.seal(data, using: try key()).combined ?? Data() },
            open: { data in try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: try key()) })
    }

    /// The Keychain has no key.
    private struct MissingKey: Error {}

    /// The replica reads and writes without suspending. The memory has the key, or the Keychain gives it again after the screen
    /// was locked, without a question.
    private static func key() throws -> SymmetricKey {
        guard let key = try SecurityService.historyKey.key ?? SecurityService.historyKey.waitForKey().get() else { throw MissingKey() }
        return key
    }
}
