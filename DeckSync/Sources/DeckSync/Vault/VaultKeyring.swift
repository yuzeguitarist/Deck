// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Where keys are kept that all devices of an iCloud account get, sooner or later.
public protocol KeyStore: Sendable {
    func keys() throws -> [VaultKey]
    func add(_ key: VaultKey) throws
    func remove(_ id: VaultKey.ID) throws
}

/// The keys of a person's iCloud that this device has: from iCloud Keychain, and from other devices
/// directly.
public struct VaultKeyring: Sendable {
    private static let name = "vault-keys"
    private static let formerName = "former-vault-keys"
    /// A device that was away for longer has to be paired again.
    private static let formerLifetime: TimeInterval = 90 * 24 * 3600

    private struct Former: Codable {
        let key: Data
        let since: Date
    }

    private let shared: any KeyStore
    private let own: any SecretStore

    /// - Parameters:
    ///   - shared: iCloud Keychain.
    ///   - own: For this device alone. It can be the store that `NearbyLink` uses.
    public init(shared: any KeyStore, own: any SecretStore) {
        self.shared = shared
        self.own = own
    }

    private func ownKeys() throws -> [VaultKey] {
        VaultKey.list(try own.read(Self.name) ?? Data())
    }

    private func setOwnKeys(_ keys: [VaultKey]) throws {
        try own.write(Self.name, keys.isEmpty ? nil : keys.reduce(Data()) { $0 + $1.bytes })
    }

    func key(_ id: VaultKey.ID) throws -> VaultKey? {
        try ownKeys().first { $0.id == id } ?? shared.keys().first { $0.id == id }
    }

    /// For migrating a former keyboard zone. Does not reactivate the key or extend its lifetime.
    public func previousSealer(for id: VaultKey.ID) throws -> Sealer? {
        let previous = try key(id) ?? formerKeys().first { $0.id == id }
        return previous.map { Sealer(key: $0) }
    }

    func sharedKeys() throws -> [VaultKey] { try shared.keys() }

    /// For this device alone.
    func keep(_ key: VaultKey) throws {
        let keys = try ownKeys()
        if !keys.contains(key) { try setOwnKeys(keys + [key]) }
    }

    func drop(_ id: VaultKey.ID) throws { try setOwnKeys(ownKeys().filter { $0.id != id }) }

    /// For all devices of the account.
    func share(_ key: VaultKey) throws { if try !shared.keys().contains(key) { try shared.add(key) } }

    /// Nothing is sealed with the key any more.
    func unshare(_ id: VaultKey.ID) throws { try shared.remove(id) }

    /// The other keys do not count any more. Devices that only have one of them can still be recognized by it
    /// for a while, and proofs under it can be checked. See `NearbyLink`.
    func leaveBehind(except counting: Set<VaultKey.ID>, now: Date = Date()) throws {
        let left = try ownKeys().filter { !counting.contains($0.id) }
        guard !left.isEmpty else { return }
        let former = try formerEntries(now).filter { entry in !left.contains { $0.bytes == entry.key } } + left.map { Former(key: $0.bytes, since: now) }
        try own.write(Self.formerName, try PropertyListEncoder.binary.encode(former))
        try setOwnKeys(ownKeys().filter { counting.contains($0.id) })
    }

    private func formerEntries(_ now: Date) throws -> [Former] {
        guard let data = try own.read(Self.formerName) else { return [] }
        return try PropertyListDecoder().decode([Former].self, from: data).filter { now.timeIntervalSince($0.since) < Self.formerLifetime }
    }

    func formerKeys(now: Date = Date()) throws -> [VaultKey] { try formerEntries(now).compactMap { VaultKey(bytes: $0.key) } }
}
