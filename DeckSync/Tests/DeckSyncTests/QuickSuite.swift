// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

@testable import DeckSync

// Algorithms that are made up for the tests. They show that a suite with others works without a change
// to the handshake, and the tests that are about something else do not wait for the real ones.

/// Elliptic curve P-256 as a key agreement, under a number of its own.
struct MadeUpAgreement: KeyAgreement {
    var id: UInt16 = 0xFF01
    let name = "Made-up agreement"
    let publicKeyLength = 65
    let ciphertextLength = 65

    func makeKey() throws -> AgreementKey {
        let secret = P256.KeyAgreement.PrivateKey()
        return AgreementKey(publicKey: secret.publicKey.x963Representation) { try Self.agree(secret, $0) }
    }

    func encapsulate(to publicKey: Data) throws -> (ciphertext: Data, shared: SymmetricKey) {
        let secret = P256.KeyAgreement.PrivateKey()
        return (secret.publicKey.x963Representation, try Self.agree(secret, publicKey))
    }

    private static func agree(_ secret: P256.KeyAgreement.PrivateKey, _ other: Data) throws -> SymmetricKey {
        try secret.sharedSecretFromKeyAgreement(with: .init(x963Representation: other)).withUnsafeBytes { SymmetricKey(data: $0) }
    }
}

struct MadeUpScheme: SignatureScheme {
    var id: UInt16 = 0xFF01
    let name = "Made-up signature"
    let publicKeyLength = 32
    let signatureLength = 64

    func makeKey() throws -> SecretBytes { SecretBytes(Curve25519.Signing.PrivateKey().rawRepresentation) }
    private func key(_ key: SecretBytes) throws -> Curve25519.Signing.PrivateKey { try .init(rawRepresentation: key.data) }
    func publicKey(of secret: SecretBytes) throws -> Data { try key(secret).publicKey.rawRepresentation }
    func sign(_ message: Data, context: Data, with secret: SecretBytes) throws -> Data { try key(secret).signature(for: context + [0] + message) }
    func isValid(_ signature: Data, for message: Data, context: Data, by publicKey: Data) -> Bool {
        (try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey))?.isValidSignature(signature, for: context + [0] + message) == true
    }
}

/// ChaCha20-Poly1305 with one more byte behind it and a longer nonce.
struct MadeUpCipher: Cipher {
    let id: UInt8 = 0xF1
    let name = "Made-up cipher"
    let nonceLength = 24
    let overhead = 17

    func seal(_ plain: Data, _ key: SymmetricKey, nonce: Data, authenticating: Data) throws -> Data {
        try ChaChaPolyCipher().seal(plain, key, nonce: nonce.suffix(12), authenticating: authenticating + nonce) + [7]
    }

    func open(_ sealed: Data, _ key: SymmetricKey, nonce: Data, authenticating: Data) throws -> Data {
        guard sealed.last == 7 else { throw CryptoError.rejected }
        return try ChaChaPolyCipher().open(sealed.dropLast(), key, nonce: nonce.suffix(12), authenticating: authenticating + nonce)
    }
}

extension SuiteID {
    static let quick = SuiteID(rawValue: 0xFF01)
    /// Has one more key agreement, one more signature, another hash function and another cipher.
    static let madeUp = SuiteID(rawValue: 0xFF02)
}

extension Suite {
    static let quick = Suite(
        id: .quick, strength: 0, agreements: [X25519Agreement()], signatures: [MadeUpScheme()], derivation: .sha384, cipher: AESGCMCipher())
    static let madeUp = Suite(
        id: .madeUp, strength: 9, agreements: [X25519Agreement(), MadeUpAgreement()], signatures: [MadeUpScheme(), MadeUpScheme(id: 0xFF02)],
        derivation: HashDerivation<SHA512>(id: 0xF1, name: "SHA-512"), cipher: MadeUpCipher())
}

extension CryptoProfile {
    /// - Parameter connections: What a device does with which suite.
    static func test(_ connections: SuitePolicy, storage: SuitePolicy = .init(offered: [.storageAES], accepted: [.storageChaCha])) -> CryptoProfile {
        CryptoProfile(suites: registry(usesEnclave: false, usesSystem: true) + [.quick, .madeUp], connections: connections, storage: storage)
    }

    static let quick = test(SuitePolicy(offered: [.quick]))
    /// What the apps use, without the Secure Enclave of this Mac.
    static let real = make(usesEnclave: false)
}
