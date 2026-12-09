// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import DeckPQ
import Foundation

/// One of several ways to agree on a secret that run side by side. The result of all is safe as long as
/// one of them is.
///
/// One side makes a key for this connection alone and sends the public part. The other makes a secret
/// with it and sends what only the first side can open.
protocol KeyAgreement: Sendable {
    /// Never given to anything else. Numbers from 0x0100 are for methods that are based on codes.
    var id: UInt16 { get }
    var name: String { get }
    var publicKeyLength: Int { get }
    var ciphertextLength: Int { get }
    func makeKey() throws -> AgreementKey
    func encapsulate(to publicKey: Data) throws -> (ciphertext: Data, shared: SymmetricKey)
}

struct AgreementKey: Sendable {
    let publicKey: Data
    let open: @Sendable (_ ciphertext: Data) throws -> SymmetricKey
}

struct X25519Agreement: KeyAgreement {
    let id: UInt16 = 1
    let name = "X25519"
    let publicKeyLength = 32
    let ciphertextLength = 32

    func makeKey() throws -> AgreementKey {
        let secret = Curve25519.KeyAgreement.PrivateKey()
        return AgreementKey(publicKey: secret.publicKey.rawRepresentation) { try Self.agree(secret, $0) }
    }

    func encapsulate(to publicKey: Data) throws -> (ciphertext: Data, shared: SymmetricKey) {
        let secret = Curve25519.KeyAgreement.PrivateKey()
        return (secret.publicKey.rawRepresentation, try Self.agree(secret, publicKey))
    }

    private static func agree(_ secret: Curve25519.KeyAgreement.PrivateKey, _ other: Data) throws -> SymmetricKey {
        try secret.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: other)).withUnsafeBytes { SymmetricKey(data: $0) }
    }
}

/// ML-KEM-1024 of FIPS 203: CryptoKit where it has it, otherwise the portable code.
struct MLKEM1024Agreement: KeyAgreement {
    let id: UInt16 = 2
    let name = "ML-KEM-1024"
    let publicKeyLength = Int(DECKPQ_MLKEM1024_PUBLIC_KEY)
    let ciphertextLength = Int(DECKPQ_MLKEM1024_CIPHERTEXT)
    var usesSystem = true

    func makeKey() throws -> AgreementKey {
        if usesSystem, #available(macOS 26, iOS 26, *) {
            let secret = try MLKEM1024.PrivateKey.generate()
            return AgreementKey(publicKey: secret.publicKey.rawRepresentation) { try secret.decapsulate($0) }
        }
        return try Self.makeKey(coins: .random(Int(DECKPQ_MLKEM1024_KEYPAIR_COINS)))
    }

    /// - Parameter coins: What FIPS 203 calls d and z.
    static func makeKey(coins: SecretBytes) throws -> AgreementKey {
        var publicKey = Data()
        let secret = try SecretBytes(count: Int(DECKPQ_MLKEM1024_SECRET_KEY)) { secret in
            publicKey = try Data(count: Int(DECKPQ_MLKEM1024_PUBLIC_KEY)) { deckpq_mlkem1024_keypair($0, secret, coins.pointer) }
        }
        return AgreementKey(publicKey: publicKey) { ciphertext in
            guard ciphertext.count == Int(DECKPQ_MLKEM1024_CIPHERTEXT) else { throw CryptoError.malformed }
            return try SecretBytes(count: Int(DECKPQ_MLKEM1024_SHARED)) { shared in
                guard ciphertext.withPointer({ deckpq_mlkem1024_decapsulate(shared, $0, secret.pointer) }) == 0 else { throw CryptoError.rejected }
            }.key
        }
    }

    func encapsulate(to publicKey: Data) throws -> (ciphertext: Data, shared: SymmetricKey) {
        guard publicKey.count == publicKeyLength else { throw CryptoError.malformed }
        if usesSystem, #available(macOS 26, iOS 26, *) {
            let result = try MLKEM1024.PublicKey(rawRepresentation: publicKey).encapsulate()
            return (result.encapsulated, result.sharedSecret)
        }
        return try Self.encapsulate(to: publicKey, coins: .random(Int(DECKPQ_MLKEM1024_ENCAPSULATE_COINS)))
    }

    static func encapsulate(to publicKey: Data, coins: SecretBytes) throws -> (ciphertext: Data, shared: SymmetricKey) {
        var ciphertext = Data()
        let shared = try SecretBytes(count: Int(DECKPQ_MLKEM1024_SHARED)) { shared in
            ciphertext = try Data(count: Int(DECKPQ_MLKEM1024_CIPHERTEXT)) { target in
                publicKey.withPointer { deckpq_mlkem1024_encapsulate(target, shared, $0, coins.pointer) }
            }
        }
        return (ciphertext, shared.key)
    }
}

/// FrodoKEM-1344-AES with salt. It has no structure that ML-KEM has, and pays for that with its size.
struct Frodo1344Agreement: KeyAgreement {
    let id: UInt16 = 3
    let name = "FrodoKEM-1344-AES"
    let publicKeyLength = Int(DECKPQ_FRODO1344_PUBLIC_KEY)
    let ciphertextLength = Int(DECKPQ_FRODO1344_CIPHERTEXT)

    func makeKey() throws -> AgreementKey { try Self.makeKey(coins: .random(Int(DECKPQ_FRODO1344_KEYPAIR_COINS))) }

    static func makeKey(coins: SecretBytes) throws -> AgreementKey {
        var publicKey = Data()
        let secret = try SecretBytes(count: Int(DECKPQ_FRODO1344_SECRET_KEY)) { secret in
            publicKey = try Data(count: Int(DECKPQ_FRODO1344_PUBLIC_KEY)) { deckpq_frodo1344_keypair($0, secret, coins.pointer) }
        }
        return AgreementKey(publicKey: publicKey) { try Self.open($0, with: secret) }
    }

    static func open(_ ciphertext: Data, with secret: SecretBytes) throws -> SymmetricKey {
        guard ciphertext.count == Int(DECKPQ_FRODO1344_CIPHERTEXT), secret.count == Int(DECKPQ_FRODO1344_SECRET_KEY) else { throw CryptoError.malformed }
        return try SecretBytes(count: Int(DECKPQ_FRODO1344_SHARED)) { shared in
            guard ciphertext.withPointer({ deckpq_frodo1344_decapsulate(shared, $0, secret.pointer) }) == 0 else { throw CryptoError.rejected }
        }.key
    }

    func encapsulate(to publicKey: Data) throws -> (ciphertext: Data, shared: SymmetricKey) {
        try Self.encapsulate(to: publicKey, coins: .random(Int(DECKPQ_FRODO1344_ENCAPSULATE_COINS)))
    }

    static func encapsulate(to publicKey: Data, coins: SecretBytes) throws -> (ciphertext: Data, shared: SymmetricKey) {
        guard publicKey.count == Int(DECKPQ_FRODO1344_PUBLIC_KEY) else { throw CryptoError.malformed }
        var ciphertext = Data()
        let shared = try SecretBytes(count: Int(DECKPQ_FRODO1344_SHARED)) { shared in
            ciphertext = try Data(count: Int(DECKPQ_FRODO1344_CIPHERTEXT)) { target in
                publicKey.withPointer { deckpq_frodo1344_encapsulate(target, shared, $0, coins.pointer) }
            }
        }
        return (ciphertext, shared.key)
    }
}
