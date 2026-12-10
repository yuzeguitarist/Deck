// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import DeckPQ
import Foundation
import Security

/// A way to sign. A device signs with several at once, and all of them have to be right.
protocol SignatureScheme: Sendable {
    var id: UInt16 { get }
    var name: String { get }
    var publicKeyLength: Int { get }
    var signatureLength: Int { get }
    /// A new key, in a form that can be stored. Only this scheme can read it.
    func makeKey() throws -> SecretBytes
    func publicKey(of key: SecretBytes) throws -> Data
    /// - Parameter context: What the signature is for. It counts for nothing else.
    func sign(_ message: Data, context: Data, with key: SecretBytes) throws -> Data
    func isValid(_ signature: Data, for message: Data, context: Data, by publicKey: Data) -> Bool
}

/// ML-DSA-87 of FIPS 204.
struct MLDSA87Scheme: SignatureScheme {
    let id: UInt16 = 1
    let name = "ML-DSA-87"
    let publicKeyLength = Int(DECKPQ_MLDSA87_PUBLIC_KEY)
    let signatureLength = Int(DECKPQ_MLDSA87_SIGNATURE)
    var usesSystem = true
    /// Whether the key is made in the Secure Enclave and never leaves it.
    var usesEnclave = false

    /// The first byte of a stored key.
    private enum Form { static let seed: UInt8 = 1, enclave: UInt8 = 2 }

    func makeKey() throws -> SecretBytes {
        if usesEnclave, let key = enclaveKey() { return key }
        return SecretBytes(Data([Form.seed]) + (try SecretBytes.random(32).data))
    }

    /// Nil when there is no Secure Enclave, or it does not work for this process. It has to work in the
    /// background as well, while the device is locked.
    private func enclaveKey() -> SecretBytes? {
        guard #available(macOS 26, iOS 26, *), SecureEnclave.isAvailable,
            let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, nil),
            let key = try? SecureEnclave.MLDSA87.PrivateKey(accessControl: access)
        else { return nil }
        let stored = SecretBytes(Data([Form.enclave]) + key.dataRepresentation)
        guard let signature = try? sign(Data(), context: Data(), with: stored), let publicKey = try? publicKey(of: stored),
            isValid(signature, for: Data(), context: Data(), by: publicKey)
        else { return nil }
        return stored
    }

    private func seed(of key: SecretBytes) throws -> SecretBytes {
        guard key.count == 33, key.pointer[0] == Form.seed else { throw CryptoError.malformed }
        return SecretBytes(key.data.dropFirst())
    }

    func publicKey(of key: SecretBytes) throws -> Data {
        if key.pointer[0] == Form.enclave {
            guard #available(macOS 26, iOS 26, *) else { throw CryptoError.unavailable }
            return try SecureEnclave.MLDSA87.PrivateKey(dataRepresentation: key.data.dropFirst()).publicKey.rawRepresentation
        }
        return try Self.keyPair(seed(of: key)).publicKey
    }

    static func keyPair(_ seed: SecretBytes) throws -> (publicKey: Data, secretKey: SecretBytes) {
        var publicKey = Data()
        let secretKey = try SecretBytes(count: Int(DECKPQ_MLDSA87_SECRET_KEY)) { secret in
            publicKey = try Data(count: Int(DECKPQ_MLDSA87_PUBLIC_KEY)) { deckpq_mldsa87_keypair($0, secret, seed.pointer) }
        }
        return (publicKey, secretKey)
    }

    func sign(_ message: Data, context: Data, with key: SecretBytes) throws -> Data {
        if key.pointer[0] == Form.enclave {
            guard #available(macOS 26, iOS 26, *) else { throw CryptoError.unavailable }
            return try SecureEnclave.MLDSA87.PrivateKey(dataRepresentation: key.data.dropFirst()).signature(for: message, context: context)
        }
        let seed = try seed(of: key)
        if usesSystem, #available(macOS 26, iOS 26, *) {
            return try MLDSA87.PrivateKey(seedRepresentation: seed.data, publicKey: nil).signature(for: message, context: context)
        }
        return try Self.sign(message, context: context, with: Self.keyPair(seed).secretKey, coins: .random(Int(DECKPQ_MLDSA87_SIGN_COINS)))
    }

    static func sign(_ message: Data, context: Data, with secretKey: SecretBytes, coins: SecretBytes) throws -> Data {
        try Data(count: Int(DECKPQ_MLDSA87_SIGNATURE)) { target in
            message.withPointer { message0 in
                context.withPointer { deckpq_mldsa87_sign(target, message0, message.count, $0, context.count, secretKey.pointer, coins.pointer) }
            }
        }
    }

    func isValid(_ signature: Data, for message: Data, context: Data, by publicKey: Data) -> Bool {
        guard publicKey.count == publicKeyLength, signature.count == signatureLength else { return false }
        if usesSystem, #available(macOS 26, iOS 26, *) {
            return (try? MLDSA87.PublicKey(rawRepresentation: publicKey))?.isValidSignature(signature, for: message, context: context) == true
        }
        return signature.withPointer { signature0 in
            message.withPointer { message0 in
                context.withPointer { context0 in
                    publicKey.withPointer {
                        deckpq_mldsa87_verify(signature0, signature.count, message0, message.count, context0, context.count, $0) == 0
                    }
                }
            }
        }
    }
}

/// SLH-DSA-SHA2-256f of FIPS 205. It needs nothing but a hash function.
struct SLHDSA256fScheme: SignatureScheme {
    let id: UInt16 = 2
    let name = "SLH-DSA-SHA2-256f"
    let publicKeyLength = Int(DECKPQ_SLHDSA256F_PUBLIC_KEY)
    let signatureLength = Int(DECKPQ_SLHDSA256F_SIGNATURE)

    func makeKey() throws -> SecretBytes { try Self.keyPair(.random(Int(DECKPQ_SLHDSA256F_KEYPAIR_COINS))).secretKey }

    static func keyPair(_ coins: SecretBytes) throws -> (publicKey: Data, secretKey: SecretBytes) {
        var publicKey = Data()
        let secretKey = try SecretBytes(count: Int(DECKPQ_SLHDSA256F_SECRET_KEY)) { secret in
            publicKey = try Data(count: Int(DECKPQ_SLHDSA256F_PUBLIC_KEY)) { deckpq_slhdsa256f_keypair($0, secret, coins.pointer) }
        }
        return (publicKey, secretKey)
    }

    /// The last half of the secret key.
    func publicKey(of key: SecretBytes) throws -> Data {
        guard key.count == Int(DECKPQ_SLHDSA256F_SECRET_KEY) else { throw CryptoError.malformed }
        return Data(key.data.suffix(publicKeyLength))
    }

    func sign(_ message: Data, context: Data, with key: SecretBytes) throws -> Data {
        guard key.count == Int(DECKPQ_SLHDSA256F_SECRET_KEY) else { throw CryptoError.malformed }
        return try Self.sign(message, context: context, with: key, coins: .random(Int(DECKPQ_SLHDSA256F_SIGN_COINS)))
    }

    static func sign(_ message: Data, context: Data, with secretKey: SecretBytes, coins: SecretBytes) throws -> Data {
        try Data(count: Int(DECKPQ_SLHDSA256F_SIGNATURE)) { target in
            message.withPointer { message0 in
                context.withPointer { deckpq_slhdsa256f_sign(target, message0, message.count, $0, context.count, secretKey.pointer, coins.pointer) }
            }
        }
    }

    func isValid(_ signature: Data, for message: Data, context: Data, by publicKey: Data) -> Bool {
        guard publicKey.count == publicKeyLength, signature.count == signatureLength else { return false }
        return signature.withPointer { signature0 in
            message.withPointer { message0 in
                context.withPointer { context0 in
                    publicKey.withPointer {
                        deckpq_slhdsa256f_verify(signature0, signature.count, message0, message.count, context0, context.count, $0) == 0
                    }
                }
            }
        }
    }
}
