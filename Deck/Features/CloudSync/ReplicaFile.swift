// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import DeckSync
import Foundation
import os
import SQLite3

/// The file that the replica is in, beside the history.
nonisolated struct ReplicaFile: Sendable {
    private static let identityKey = "mac.identity"

    let directory: String

    var path: String { (directory as NSString).appendingPathComponent("Sync.sqlite") }

    /// - Parameter isProtected: Whether what is stored has to be encrypted with the key of the
    ///   history. A file that is stored in the other way is converted first.
    func open(device: UInt64, isProtected: Bool, committed: @escaping @Sendable ([Replica.Change]) -> Void) throws -> Replica {
        let protection = Self.protection()
        if FileManager.default.fileExists(atPath: path) {
            do {
                try Replica.convert(path, isProtected: isProtected, with: protection)
            } catch let error where Self.isUnusable(error) {
                // Without its key the file is worth nothing. iCloud and the history have everything.
                log.error("The sync file is made anew: \(error)")
                remove()
            }
        }
        return try Replica(path: path, device: device, protection: isProtected ? protection : nil, committed: committed)
    }

    /// Whether the file can never be read again: the Keychain has no key for it, it was sealed with another
    /// one, or it is damaged. Other problems, such as a busy file or a Keychain that cannot be read now, may go
    /// away: opening fails and is tried again later.
    private static func isUnusable(_ error: any Error) -> Bool {
        if error is ShortLivedKey.Missing || error is CryptoKitError { return true }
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
        let key = ShortLivedKey()
        return Replica.Protection(
            seal: { data in try AES.GCM.seal(data, using: try key.current()).combined ?? Data() },
            open: { data in try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: try key.current()) })
    }
}

/// The key of the history, read from the Keychain again when it has not been used for a minute.
private nonisolated final class ShortLivedKey: Sendable {
    /// The Keychain has no key.
    struct Missing: Error {}

    private let cached = OSAllocatedUnfairLock<(key: SymmetricKey, until: ContinuousClock.Instant)?>(initialState: nil)

    func current() throws -> SymmetricKey {
        let now = ContinuousClock.now
        return try cached.withLock { cached in
            guard let key = try cached.flatMap({ $0.until > now ? $0.key : nil }) ?? SecurityService.storedKey() else { throw Missing() }
            cached = (key, now + .seconds(60))
            return key
        }
    }
}
