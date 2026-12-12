// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

/// Encrypts with a key of 256 bits and shows when something was changed.
protocol Cipher: Sendable {
    var id: UInt8 { get }
    var name: String { get }
    var nonceLength: Int { get }
    /// What the result is longer than the content.
    var overhead: Int { get }
    func seal(_ plain: Data, _ key: SymmetricKey, nonce: Data, authenticating: Data) throws -> Data
    func open(_ sealed: Data, _ key: SymmetricKey, nonce: Data, authenticating: Data) throws -> Data
    func openSlice(_ sealed: Data.SubSequence, _ key: SymmetricKey, nonce: Data.SubSequence, authenticating: Data) throws -> Data
}

extension Cipher {
    func openSlice(_ sealed: Data.SubSequence, _ key: SymmetricKey, nonce: Data.SubSequence, authenticating: Data) throws -> Data {
        try open(Data(sealed), key, nonce: Data(nonce), authenticating: authenticating)
    }
}

struct AESGCMCipher: Cipher {
    let id: UInt8 = 1
    let name = "AES-256-GCM"
    let nonceLength = 12
    let overhead = 16

    func seal(_ plain: Data, _ key: SymmetricKey, nonce: Data, authenticating: Data) throws -> Data {
        let box = try AES.GCM.seal(plain, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: authenticating)
        var out = Data(capacity: box.ciphertext.count + box.tag.count)
        out.append(box.ciphertext)
        out.append(box.tag)
        return out
    }

    func open(_ sealed: Data, _ key: SymmetricKey, nonce: Data, authenticating: Data) throws -> Data {
        try openSlice(sealed[...], key, nonce: nonce[...], authenticating: authenticating)
    }

    func openSlice(_ sealed: Data.SubSequence, _ key: SymmetricKey, nonce: Data.SubSequence, authenticating: Data) throws -> Data {
        guard sealed.count >= overhead else { throw CryptoError.malformed }
        let tagStart = sealed.index(sealed.endIndex, offsetBy: -overhead)
        let box = try AES.GCM.SealedBox(
            nonce: AES.GCM.Nonce(data: nonce),
            ciphertext: sealed[sealed.startIndex..<tagStart],
            tag: sealed[tagStart..<sealed.endIndex]
        )
        guard let plain = try? AES.GCM.open(box, using: key, authenticating: authenticating) else { throw CryptoError.rejected }
        return plain
    }
}

struct ChaChaPolyCipher: Cipher {
    let id: UInt8 = 2
    let name = "ChaCha20-Poly1305"
    let nonceLength = 12
    let overhead = 16

    func seal(_ plain: Data, _ key: SymmetricKey, nonce: Data, authenticating: Data) throws -> Data {
        let box = try ChaChaPoly.seal(plain, using: key, nonce: ChaChaPoly.Nonce(data: nonce), authenticating: authenticating)
        var out = Data(capacity: box.ciphertext.count + box.tag.count)
        out.append(box.ciphertext)
        out.append(box.tag)
        return out
    }

    func open(_ sealed: Data, _ key: SymmetricKey, nonce: Data, authenticating: Data) throws -> Data {
        try openSlice(sealed[...], key, nonce: nonce[...], authenticating: authenticating)
    }

    func openSlice(_ sealed: Data.SubSequence, _ key: SymmetricKey, nonce: Data.SubSequence, authenticating: Data) throws -> Data {
        guard sealed.count >= overhead else { throw CryptoError.malformed }
        let tagStart = sealed.index(sealed.endIndex, offsetBy: -overhead)
        let box = try ChaChaPoly.SealedBox(
            nonce: ChaChaPoly.Nonce(data: nonce),
            ciphertext: sealed[sealed.startIndex..<tagStart],
            tag: sealed[tagStart..<sealed.endIndex]
        )
        guard let plain = try? ChaChaPoly.open(box, using: key, authenticating: authenticating) else { throw CryptoError.rejected }
        return plain
    }
}
