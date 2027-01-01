// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Shared key storage for steganography payloads

import CryptoKit
import Foundation

final class SteganographyKeyStore {
    nonisolated static let shared = SteganographyKeyStore()

    private let hkdfSalt = Data("deck-stego-salt".utf8)

    nonisolated private init() {}

    func storePassphrase(_ passphrase: String) async -> Bool {
        await SecurityService.passphraseKey.replace(with: deriveKey(from: passphrase))
    }

    func clearSharedKey() async -> Bool {
        await SecurityService.passphraseKey.replace(with: nil)
    }

    private func deriveKey(from passphrase: String) -> SymmetricKey {
        let passData = Data(passphrase.utf8)
        let inputKey = SymmetricKey(data: passData)
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: inputKey,
            salt: hkdfSalt,
            info: Data(),
            outputByteCount: 32
        )
    }
}
