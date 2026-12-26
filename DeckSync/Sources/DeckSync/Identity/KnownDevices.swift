// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

/// What this device remembers of others: who they are, and the secrets for the next connection. The
/// steps are those of Spec/Resume.tla. Every one of them is stored before it counts.
struct KnownDevices: Sendable {
    struct Entry: Codable, Sendable {
        /// The keys that the device had when it was met first, or that followed them.
        var identity: IdentityFingerprint
        /// The newest first.
        var secrets: [ChainSecret]
        /// When the two ran the whole agreement, or mixed in fresh secrets, for the last time.
        var agreed: Date
        /// The shared secret under which they met.
        var key: VaultKey.ID
        /// Keys of iCloud that the device may get from this one.
        var vaults: Set<VaultKey.ID> = []
    }

    private static let name = "devices"
    /// What two devices keep does not grow. This is only for the case that one never hears of the other.
    private static let mostSecrets = 8

    private let store: any SecretStore
    private let profile: CryptoProfile
    private(set) var entries: [String: Entry]

    init(_ store: any SecretStore, _ profile: CryptoProfile) throws {
        self.store = store
        self.profile = profile
        entries = try store.read(Self.name).map { try PropertyListDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        // A suite that is out of use is not resumed.
        for id in entries.keys { entries[id]?.secrets.removeAll { !profile.connections.allows($0.suite) || profile[$0.suite] == nil || $0.generation > ChainSecret.lastGeneration } }
    }

    subscript(_ device: String) -> Entry? { entries[device] }

    /// For tags.
    var secrets: [NearbyHandshake.Known] {
        entries.sorted { $0.key < $1.key }.flatMap { device, entry in entry.secrets.prefix(4).map { .init(device: device, secret: $0) } }
    }

    private mutating func change(_ work: (inout [String: Entry]) -> Void) throws {
        var new = entries
        work(&new)
        try store.write(Self.name, try PropertyListEncoder.binary.encode(new))
        entries = new
    }

    /// Sorted, and nothing that is older than all that there was: that is past and does not come back.
    private func keep(_ secret: ChainSecret, in secrets: [ChainSecret]) -> [ChainSecret]? {
        guard let suite = profile[secret.suite] else { return nil }
        if secrets.contains(secret) { return secrets }
        if let oldest = secrets.last, secret.isOlder(than: oldest, suite) { return nil }
        return Array((secrets + [secret]).sorted { $1.isOlder(than: $0, suite) }.prefix(Self.mostSecrets))
    }

    /// Agree: the two have met for the first time, or had nothing in common any more.
    ///
    /// - Parameter vaults: Keys of iCloud that the device may have. Nil when it was recognized, and what it
    ///   may have stays.
    mutating func meet(
        _ device: String, _ identity: IdentityFingerprint, _ secret: ChainSecret, key: VaultKey.ID, vaults: Set<VaultKey.ID>? = nil, at date: Date
    ) throws {
        try change {
            let allowed = vaults ?? $0[device]?.vaults ?? []
            $0[device] = Entry(identity: identity, secrets: [secret], agreed: date, key: key, vaults: allowed)
        }
    }

    /// Those of the devices that are known, with their keys as they are now.
    func guests(among devices: Set<String>) -> VaultGuests {
        VaultGuests(devices: entries.filter { devices.contains($0.key) }.mapValues(\.identity))
    }

    /// The devices of the list may have a key of iCloud from now on. One that was not met yet is remembered by
    /// its keys. One that is known with other keys than those of the list is somebody else.
    mutating func allow(_ guests: VaultGuests, _ vault: VaultKey.ID) throws {
        let new = guests.devices.filter { device, identity in entries[device].map { $0.identity == identity && !$0.vaults.contains(vault) } ?? true }
        guard !new.isEmpty else { return }
        try change {
            for (device, identity) in new {
                $0[device, default: Entry(identity: identity, secrets: [], agreed: .distantPast, key: vault)].vaults.insert(vault)
            }
        }
    }

    func guests(of vault: VaultKey.ID) -> VaultGuests {
        VaultGuests(devices: entries.filter { $0.value.vaults.contains(vault) }.mapValues(\.identity))
    }

    func mayHave(_ device: String, _ vault: VaultKey.ID) -> Bool { entries[device]?.vaults.contains(vault) == true }

    /// The generation that the next whole agreement has to have at least.
    func nextGeneration(with device: String) -> Int { (entries[device]?.secrets.map(\.generation).max() ?? 0) + 1 }

    /// Advance. Returns the mark to send, or nil when both have gone further already.
    mutating func advance(_ device: String, after used: ChainSecret, key: VaultKey.ID) throws -> Data? {
        guard let suite = profile[used.suite], let entry = entries[device], let secrets = keep(used.next(suite), in: entry.secrets) else { return nil }
        try change {
            $0[device]?.secrets = secrets
            $0[device]?.key = key
        }
        return used.next(suite).mark(suite)
    }

    /// Confirm. The other device has a secret that this one has too, so everything older can go.
    mutating func confirm(_ device: String, _ mark: Data) throws {
        guard let entry = entries[device], let known = entry.secrets.first(where: { secret in profile[secret.suite].map { secret.mark($0) } == mark }),
            let suite = profile[known.suite]
        else { return }
        let left = entry.secrets.filter { !$0.isOlder(than: known, suite) }
        if left.count < entry.secrets.count { try change { $0[device]?.secrets = left } }
    }

    /// Refresh and Refreshed.
    ///
    /// - Parameter isConfirmed: Whether the other device has it already.
    mutating func mix(_ device: String, _ secret: ChainSecret, isConfirmed: Bool, at date: Date) throws -> Data? {
        guard let suite = profile[secret.suite], let entry = entries[device], let secrets = keep(secret, in: entry.secrets) else { return nil }
        try change {
            $0[device]?.secrets = isConfirmed ? secrets.filter { !$0.isOlder(than: secret, suite) } : secrets
            $0[device]?.agreed = date
        }
        return secret.mark(suite)
    }

    /// The device has new keys, and the old ones have signed them.
    mutating func follow(_ device: String, to identity: IdentityFingerprint) throws { try change { $0[device]?.identity = identity } }

    mutating func forget(_ device: String) throws {
        if entries[device] != nil { try change { $0[device] = nil } }
    }

    /// Devices that were met under a key that does not count any more.
    mutating func forgetAll(with key: VaultKey.ID) throws { try change { $0 = $0.filter { $0.value.key != key } } }
}
