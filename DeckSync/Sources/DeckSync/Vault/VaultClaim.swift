// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// How the devices of a person get the key of their iCloud.
public enum VaultMode: String, Sendable, Codable, CaseIterable {
    /// Through iCloud Keychain, without pairing.
    case automatic
    /// From another device directly. The key is never in iCloud Keychain.
    case pairedOnly
}

/// The devices that may get the key of iCloud from another one, with their keys at that time. In the mode
/// `pairedOnly` nobody else gets it, except with a code.
struct VaultGuests: Sendable, Equatable, Codable {
    var devices: [String: IdentityFingerprint] = [:]
}

/// The record that says which key counts. It does not contain the key.
///
/// Whoever is in the iCloud account can write the record. So a claim that replaces another one has a proof
/// that only a device with the key before could make, and the whole has a seal under the key that counts.
struct VaultClaim: Sendable, Equatable, Codable {
    struct Place: Sendable, Equatable, Codable {
        let key: VaultKey.ID
        let mode: VaultMode
    }

    /// One claim followed another.
    struct Step: Sendable, Equatable, Codable {
        let from: Place
        let to: Place
        /// Of the claim that it led to.
        let number: Int
        let suite: UInt16
        let proof: Data
    }

    /// A device that was away while more steps were made has to join with a code.
    static let mostSteps = 16
    /// Nobody gets here. It only keeps the number from running over.
    static let highestNumber = 1 << 40

    let place: Place
    /// Keys whose zones have not been cleared away yet.
    let old: [VaultKey.ID]
    /// Grows with every change.
    let number: Int
    /// The last ones, the newest at the end.
    let steps: [Step]
    let suite: UInt16
    let seal: Data
    /// What iCloud gave out with this version of the record.
    var version = Data()

    var key: VaultKey.ID { place.key }
    var mode: VaultMode { place.mode }
}

extension VaultClaim {
    /// With a seal, if there is a key to make it with. Without one it only says what is known.
    init(_ place: Place, old: [VaultKey.ID] = [], number: Int, steps: [Step] = [], sealedBy key: VaultKey?, _ profile: CryptoProfile = .standard) {
        let suite = profile.storage.current
        self.init(place: place, old: old, number: number, steps: steps, suite: suite.rawValue, seal: Data())
        guard let key, key.id == place.key, let code = Self.code("claim.seal", sealed, key, suite, profile) else { return }
        self = VaultClaim(place: place, old: old, number: number, steps: steps, suite: suite.rawValue, seal: code)
    }

    /// The claim that follows this one. Without another key only the mode changes.
    ///
    /// - Parameter before: The key of this claim.
    func followed(by key: VaultKey, _ mode: VaultMode, before: VaultKey, _ profile: CryptoProfile = .standard) -> VaultClaim {
        let next = Place(key: key.id, mode: mode)
        let suite = profile.storage.current
        let proof = Self.code("claim.proof", Self.proven(place, next, number + 1), before, suite, profile) ?? Data()
        let step = Step(from: place, to: next, number: number + 1, suite: suite.rawValue, proof: proof)
        return VaultClaim(
            next, old: key.id == self.key ? old : old + [self.key], number: number + 1, steps: (steps + [step]).suffix(Self.mostSteps), sealedBy: key,
            profile)
    }

    /// The same key in the same mode.
    func renewed(old: [VaultKey.ID], by key: VaultKey, _ profile: CryptoProfile = .standard) -> VaultClaim {
        VaultClaim(place, old: old, number: number + 1, steps: steps, sealedBy: key, profile)
    }

    func isSealed(by key: VaultKey, _ profile: CryptoProfile = .standard) -> Bool {
        key.id == self.key && Self.isValid(seal, "claim.seal", sealed, key, suite, profile)
    }

    /// Everything apart from the seal and the version.
    private var sealed: Data {
        var writer = ByteWriter()
        Self.write(place, to: &writer)
        writer.varint(UInt64(number))
        writer.varint(UInt64(old.count))
        old.forEach { writer.string($0) }
        writer.varint(UInt64(steps.count))
        for step in steps {
            writer.bytes(Self.proven(step.from, step.to, step.number))
            writer.varint(UInt64(step.suite))
            writer.bytes(step.proof)
        }
        return writer.data
    }

    private static func write(_ place: Place, to writer: inout ByteWriter) {
        writer.string(place.key)
        writer.string(place.mode.rawValue)
    }

    fileprivate static func proven(_ from: Place, _ to: Place, _ number: Int) -> Data {
        var writer = ByteWriter()
        write(from, to: &writer)
        write(to, to: &writer)
        writer.varint(UInt64(number))
        return writer.data
    }

    private static func code(_ name: String, _ message: Data, _ key: VaultKey, _ suite: SuiteID, _ profile: CryptoProfile) -> Data? {
        profile[suite].map { $0.derivation.code(for: message, with: key.derive(name, with: $0)) }
    }

    fileprivate static func isValid(_ code: Data, _ name: String, _ message: Data, _ key: VaultKey, _ suite: UInt16, _ profile: CryptoProfile) -> Bool {
        let id = SuiteID(rawValue: suite)
        guard profile.storage.allows(id), let suite = profile[id] else { return false }
        return suite.derivation.isValid(code, for: message, with: key.derive(name, with: suite))
    }

    /// Whether the numbers are such as a device writes. A record that others can write may have any.
    var isSound: Bool { (1...Self.highestNumber).contains(number) && steps.allSatisfy { (1...number).contains($0.number) } }
}

extension VaultClaim.Step {
    /// - Parameter key: The one before.
    func isProven(by key: VaultKey, _ profile: CryptoProfile = .standard) -> Bool {
        key.id == from.key && VaultClaim.isValid(proof, "claim.proof", VaultClaim.proven(from, to, number), key, suite, profile)
    }
}

/// A key that another device gave to this one directly.
struct VaultOffer: Sendable {
    let key: VaultKey
    /// Older ones, for the proofs between the claim that this device knows and the one that counts.
    var former: [VaultKey] = []
    /// The key of the connection. Who has the key that this device follows could prove anything with it.
    var under: VaultKey.ID?
    /// The person has just joined that device with a code.
    var isFromCode = false
}

/// Where the claim is. Only one device can change a version of it.
protocol KeyClaim: Sendable {
    /// Throws `SealError.malformed` when there is a record that no Deck has written.
    func current() async throws -> VaultClaim?
    /// Returns the claim that counts afterwards, which is another one when somebody was first.
    func create(_ claim: VaultClaim) async throws -> VaultClaim
    /// Returns nil when somebody else has changed it.
    func replace(_ old: VaultClaim, with new: VaultClaim) async throws -> VaultClaim?
    /// Writes the claim whatever there is, because the person wants it.
    func restore(_ claim: VaultClaim) async throws -> VaultClaim
}

/// What was sealed with a key. Every key has zones of its own.
protocol VaultZones: Sendable {
    /// Documents that came into the zones of an older key since `token`. Nil when there are no such zones.
    func documents(of key: VaultKey, since token: Data?) async throws -> VaultPage?
    func delete(_ key: VaultKey.ID) async throws
}

struct VaultPage: Sendable {
    var documents: [(DocumentKey, Document)]
    /// How many there are that this device cannot read now: those that only a newer Deck can read, and those
    /// that did not come.
    var unreadable: Int
    /// Where the next page begins.
    var token: Data
    var isLast: Bool

    init(documents: [(DocumentKey, Document)], unreadable: Int = 0, token: Data, isLast: Bool) {
        self.documents = documents
        self.unreadable = unreadable
        self.token = token
        self.isLast = isLast
    }
}
