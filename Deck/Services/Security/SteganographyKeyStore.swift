// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Shared key storage for steganography payloads

import CryptoKit
import Foundation
import LocalAuthentication
import Security

final class SteganographyKeyStore {
    nonisolated static let shared = SteganographyKeyStore()

    private let keychainService = "com.deck.steganography"
    private let keychainAccount = "shared-key"
    private let hkdfSalt = Data("deck-stego-salt".utf8)

    nonisolated private init() {}

    nonisolated var hasSharedKey: Bool {
        getKeyData() != nil
    }

    /// Whether a passphrase is saved, asked without reading it, so settings never trigger a Keychain prompt.
    nonisolated var isSharedKeySaved: Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query = baseQuery()
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        query[kSecUseAuthenticationContext as String] = context
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    func storePassphrase(_ passphrase: String) -> Bool {
        let key = deriveKey(from: passphrase)
        let keyData = key.withUnsafeBytes { Data($0) }
        return saveKeyData(keyData)
    }

    nonisolated func loadSharedKey() -> SymmetricKey? {
        guard let keyData = getKeyData() else { return nil }
        return SymmetricKey(data: keyData)
    }

    func clearSharedKey() {
        SecItemDelete(baseQuery() as CFDictionary)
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

    nonisolated private func getKeyData() -> Data? {
        var query = baseQuery()
        query.merge([
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]) { _, new in new }

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    private func saveKeyData(_ keyData: Data) -> Bool {
        let updateAttributes: [String: Any] = [
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(baseQuery() as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus != errSecItemNotFound {
            log.error("Failed to update stego key in Keychain: \(updateStatus)")
            return false
        }

        var query = baseQuery()
        query.merge([
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]) { _, new in new }

        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecSuccess {
            return true
        }

        log.error("Failed to save stego key to Keychain: \(status)")
        return false
    }

    nonisolated private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
    }
}
