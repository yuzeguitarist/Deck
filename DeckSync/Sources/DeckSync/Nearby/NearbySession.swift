// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

/// Protects one connection between two devices that have the same vault key.
///
/// Both sides send a random number first. The keys of the connection come from the vault key
/// and both numbers, one for each direction, and every frame has the next counter. A frame
/// that is repeated, left out, turned around or from another connection does not open.
struct NearbySession {
    static let greetingLength = 32
    static let frameLimit = 8 * 1024 * 1024

    private let sending: SymmetricKey
    private let receiving: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    init(key: VaultKey, mine: Data, theirs: Data, isCaller: Bool) {
        let salt = isCaller ? mine + theirs : theirs + mine
        let secret = key.derive(.nearby, salt: salt)
        func side(_ name: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, info: Data("deck.v1.nearby.\(name)".utf8), outputByteCount: 32)
        }
        (sending, receiving) = isCaller ? (side("caller"), side("host")) : (side("host"), side("caller"))
    }

    static func greeting() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    mutating func seal(_ plain: Data) throws -> Data {
        let box = try AES.GCM.seal(plain, using: sending, nonce: Self.nonce(sent))
        sent += 1
        return box.ciphertext + box.tag
    }

    mutating func open(_ frame: Data) throws -> Data {
        guard frame.count >= 16 else { throw SealError.malformed }
        let nonce = try Self.nonce(received)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: frame.dropLast(16), tag: frame.suffix(16))
        let plain = try AES.GCM.open(box, using: receiving)
        received += 1
        return plain
    }

    private static func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.bigEndian) { bytes.append(contentsOf: $0) }
        return try AES.GCM.Nonce(data: bytes)
    }
}
