// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
public import Foundation

/// A secret that several devices of a person share. Everything else is derived from it.
///
/// It is random and 256 bits long, and no key agreement that somebody could undo later is behind it.
public struct VaultKey: Sendable, Equatable {
    public typealias ID = String

    public let id: ID
    let secret: SymmetricKey

    public init() {
        self.init(secret: SymmetricKey(size: .bits256))
    }

    public init?(bytes: Data) {
        guard bytes.count == 32 else { return nil }
        self.init(secret: SymmetricKey(data: bytes))
    }

    private init(secret: SymmetricKey) {
        self.secret = secret
        id = Self.derive(secret, Data("deck.key-id".utf8), count: 32).withUnsafeBytes { Data($0) }.hex
    }

    /// Keys one after the other.
    static func list(_ bytes: Data) -> [VaultKey] {
        bytes.split(into: Array(repeating: 32, count: bytes.count / 32)).compactMap(VaultKey.init)
    }

    public var bytes: Data {
        secret.withUnsafeBytes { Data($0) }
    }

    /// The names of a key belong to the key and not to a suite: they stay when something is sealed with
    /// another one.
    private static func derive(_ secret: SymmetricKey, _ label: Data, count: Int = 32) -> SymmetricKey {
        HKDF<SHA384>.deriveKey(inputKeyMaterial: secret, info: label, outputByteCount: count)
    }

    /// For ids that all devices give to the same thing.
    var names: SymmetricKey { Self.derive(secret, Data("deck.names".utf8)) }
    /// For names under which devices with this key find each other.
    var announcements: SymmetricKey { Self.derive(secret, Data("deck.announcements".utf8)) }

    /// A key for one purpose of one suite. Two purposes never share a key, and neither do two suites.
    func derive(_ name: String, with suite: Suite, salt: Data = Data()) -> SymmetricKey {
        derive(suite.label(name), with: suite.derivation, salt: salt)
    }

    /// For what is said before two devices have chosen a suite.
    func derive(_ label: Data, with derivation: any KeyDerivation, salt: Data = Data()) -> SymmetricKey {
        derivation.expand(derivation.extract(secret, salt: SymmetricKey(data: salt)), label, count: 32)
    }

    public static func == (lhs: VaultKey, rhs: VaultKey) -> Bool { lhs.id == rhs.id }
}
