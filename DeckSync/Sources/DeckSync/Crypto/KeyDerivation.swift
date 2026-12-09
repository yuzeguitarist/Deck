// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

/// A hash function, and what is built on it: codes and derived keys.
protocol KeyDerivation: Sendable {
    var id: UInt8 { get }
    var name: String { get }
    var length: Int { get }
    func hash(_ data: Data) -> Data
    /// HMAC.
    func code(for message: Data, with key: SymmetricKey) -> Data
    func isValid(_ code: Data, for message: Data, with key: SymmetricKey) -> Bool
    /// The two steps of HKDF.
    func extract(_ secret: SymmetricKey, salt: SymmetricKey) -> SymmetricKey
    func expand(_ key: SymmetricKey, _ info: Data, count: Int) -> SymmetricKey
}

struct HashDerivation<Hash: HashFunction>: KeyDerivation {
    let id: UInt8
    let name: String

    var length: Int { Hash.Digest.byteCount }
    func hash(_ data: Data) -> Data { Data(Hash.hash(data: data)) }
    func code(for message: Data, with key: SymmetricKey) -> Data { Data(HMAC<Hash>.authenticationCode(for: message, using: key)) }
    func isValid(_ code: Data, for message: Data, with key: SymmetricKey) -> Bool {
        HMAC<Hash>.isValidAuthenticationCode(code, authenticating: message, using: key)
    }
    func extract(_ secret: SymmetricKey, salt: SymmetricKey) -> SymmetricKey {
        SymmetricKey(data: HKDF<Hash>.extract(inputKeyMaterial: secret, salt: salt.withUnsafeBytes { Data($0) }))
    }
    func expand(_ key: SymmetricKey, _ info: Data, count: Int) -> SymmetricKey {
        HKDF<Hash>.expand(pseudoRandomKey: key, info: info, outputByteCount: count)
    }
}

extension KeyDerivation where Self == HashDerivation<SHA384> {
    static var sha384: Self { HashDerivation<SHA384>(id: 1, name: "SHA-384") }
}
