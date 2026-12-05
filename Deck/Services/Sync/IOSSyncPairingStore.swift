// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import LocalAuthentication
import Security

nonisolated enum IOSSyncPairingStore {
    private nonisolated static let service = "com.deck.ios-sync.pairing"
    private nonisolated static let account = "active"

    nonisolated static func loadCode() -> String? {
        var ref: CFTypeRef?
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        let status = SecItemCopyMatching(query as CFDictionary, &ref)
        guard status == errSecSuccess, let data = ref as? Data, let code = String(data: data, encoding: .utf8), !code.isEmpty else {
            return nil
        }
        return code
    }

    @discardableResult
    static func saveCode(_ code: String) -> Bool {
        guard let data = code.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess { return true }
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(add as CFDictionary, nil)
            return status == errSecSuccess
        }
        return false
    }

    static func deleteCode() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// Whether a pairing code is saved, asked without reading it, so settings never trigger a Keychain prompt.
    static func pairingSaved() -> Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnAttributes as String: true,
            kSecUseAuthenticationContext as String: context
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    nonisolated static func verify(_ candidate: String) -> Bool {
        guard let current = loadCode() else { return false }
        return secureEqual(current, candidate)
    }

    /// Generates a 12-character pairing code with at least one uppercase, lowercase, digit and punctuation character.
    static func generatePairingCode() -> String {
        let upper = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        let lower = Array("abcdefghijkmnopqrstuvwxyz")
        let digits = Array("23456789")
        let punct = Array("!@#$%^&*")
        var chars: [Character] = [
            upper.randomElement()!,
            lower.randomElement()!,
            digits.randomElement()!,
            punct.randomElement()!
        ]
        let pool = upper + lower + digits + punct
        while chars.count < 12 {
            chars.append(pool.randomElement()!)
        }
        return String(chars.shuffled())
    }

    private nonisolated static func secureEqual(_ a: String, _ b: String) -> Bool {
        let au = Array(a.utf8)
        let bu = Array(b.utf8)
        guard au.count == bu.count else { return false }
        var diff: UInt8 = 0
        for i in au.indices {
            diff |= au[i] ^ bu[i]
        }
        return diff == 0
    }
}
