// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// The secret keys of this device, with which it shows other devices who it is. They never leave it.
struct DeviceIdentity: Sendable {
    private struct Key: Sendable {
        let algorithm: UInt16
        let secret: SecretBytes
        let publicKey: Data
    }

    private let keys: [Key]
    /// How the device came to its keys. Others may remember older ones.
    let successions: [IdentitySuccession]

    /// More than that nobody has missed.
    private static let mostSuccessions = 8

    var card: IdentityCard { IdentityCard(keys: keys.map { .init(algorithm: $0.algorithm, publicKey: $0.publicKey) }) }

    init(_ schemes: [any SignatureScheme]) throws {
        keys = try schemes.map(Self.makeKey)
        successions = []
    }

    private init(keys: [Key], successions: [IdentitySuccession]) {
        self.keys = keys
        self.successions = successions.suffix(Self.mostSuccessions)
    }

    private static func makeKey(_ scheme: any SignatureScheme) throws -> Key {
        let secret = try scheme.makeKey()
        return Key(algorithm: scheme.id, secret: secret, publicKey: try scheme.publicKey(of: secret))
    }

    /// One signature for each scheme, in their order.
    func sign(_ statement: Data, for purpose: IdentityPurpose, _ schemes: [any SignatureScheme]) throws -> [Data] {
        try schemes.map { scheme in
            guard let key = keys.first(where: { $0.algorithm == scheme.id }) else { throw CryptoError.unavailable }
            return try scheme.sign(statement, context: purpose.context, with: key.secret)
        }
    }

    /// With new keys for all schemes, signed by those that there are now.
    ///
    /// - Parameters:
    ///   - schemes: What the new keys are for.
    ///   - known: All schemes that this version of Deck knows, also those that it no longer uses.
    ///   - keeping: Whether a key stays that the device already has.
    func succeeded(by schemes: [any SignatureScheme], known: [any SignatureScheme], keeping: Bool) throws -> DeviceIdentity {
        let new = try schemes.map { scheme in
            try keys.first { keeping && $0.algorithm == scheme.id } ?? Self.makeKey(scheme)
        }
        let next = DeviceIdentity(keys: new, successions: [])
        guard next.card != card else { return self }
        let signers = try keys.map { key in
            guard let scheme = known.first(where: { $0.id == key.algorithm }) else { throw CryptoError.unavailable }
            return scheme
        }.sorted { $0.id < $1.id }
        let succession = IdentitySuccession(
            old: card, new: next.card, signatures: try sign(IdentitySuccession.statement(old: card, new: next.card), for: .succession, signers))
        return DeviceIdentity(keys: new, successions: successions + [succession])
    }

    /// Those that lead from what another device remembers to the keys of today. Nil when there is no way.
    func successions(from fingerprint: IdentityFingerprint, _ derivations: [any KeyDerivation]) -> [IdentitySuccession]? {
        guard let derivation = derivations.first(where: { $0.id == fingerprint.derivation }),
            let first = successions.firstIndex(where: { IdentityFingerprint(of: $0.old, with: derivation) == fingerprint })
        else { return nil }
        return Array(successions[first...])
    }

    // MARK: Storing

    private struct Stored: Codable {
        struct Key: Codable {
            let algorithm: UInt16
            let secret: Data
            let publicKey: Data
        }
        let keys: [Key]
        let successions: [IdentitySuccession]
    }

    func stored() throws -> Data {
        try PropertyListEncoder.binary.encode(Stored(
            keys: keys.map { .init(algorithm: $0.algorithm, secret: $0.secret.data, publicKey: $0.publicKey) }, successions: successions))
    }

    init(stored: Data) throws {
        let stored = try PropertyListDecoder().decode(Stored.self, from: stored)
        keys = stored.keys.map { Key(algorithm: $0.algorithm, secret: SecretBytes($0.secret), publicKey: $0.publicKey) }
        successions = stored.successions
    }
}

extension PropertyListEncoder {
    static var binary: PropertyListEncoder {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return encoder
    }
}
