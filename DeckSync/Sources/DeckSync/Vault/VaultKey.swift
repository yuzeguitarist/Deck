// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import CryptoKit
public import Foundation

/// The one secret that all devices of a person share. Everything else is derived from it.
///
/// It is random, 256 bits long, and only symmetric cryptography is built on it. There is no
/// key agreement that a quantum computer could undo later.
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
        let check = HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, info: Data("deck.v1.key-id".utf8), outputByteCount: 16)
        id = check.withUnsafeBytes { Data($0) }.hex
    }

    public var bytes: Data {
        secret.withUnsafeBytes { Data($0) }
    }

    /// A key for one purpose. Two purposes never share a key.
    public func derive(_ purpose: Purpose, salt: Data = Data()) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: secret, salt: salt, info: Data("deck.v1.\(purpose.rawValue)".utf8), outputByteCount: 32)
    }

    public enum Purpose: String, Sendable {
        case names, records, blobs, relay, nearby
    }

    public static func == (lhs: VaultKey, rhs: VaultKey) -> Bool { lhs.id == rhs.id }
}

extension Data {
    var hex: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
