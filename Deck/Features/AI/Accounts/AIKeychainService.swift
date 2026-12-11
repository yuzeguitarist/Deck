// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum AIKeychainAccount: String {
    case openaiAPIKey = "openai_api_key"
    case anthropicAPIKey = "anthropic_api_key"
    case openRouterAPIKey = "openrouter_api_key"
    case compatibleAPIKey = "compatible_api_key"
    case localAPIKey = "local_api_key"
}

final class AIKeychainService {
    static let shared = AIKeychainService()

    private let serviceName = "com.deck.ai"

    private init() {}

    func getAPIKey(for provider: AIProviderType) -> String? {
        guard let account = accountName(for: provider) else { return nil }
        #if DEBUG
        if MemOptIsolation.isActive { return IsolatedKeychain[account].map { String(decoding: $0, as: UTF8.self) } }
        #endif
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func setAPIKey(_ key: String, for provider: AIProviderType) -> Bool {
        guard let account = accountName(for: provider) else { return false }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            return deleteAPIKey(for: provider)
        }

        let data = Data(trimmed.utf8)
        #if DEBUG
        if MemOptIsolation.isActive {
            IsolatedKeychain[account] = data
            rememberHint(of: trimmed, for: provider)
            return true
        }
        #endif

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            rememberHint(of: trimmed, for: provider)
            return true
        }
        if updateStatus != errSecItemNotFound {
            AppLogger.shared.error("AIKeychainService: updating the keychain failed status=\(updateStatus)")
            return false
        }

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus != errSecSuccess {
            AppLogger.shared.error("AIKeychainService: adding to the keychain failed status=\(addStatus)")
            return false
        }
        rememberHint(of: trimmed, for: provider)
        return true
    }

    /// Whether a key is saved, from the hint kept beside it; never reads the Keychain.
    func hasAPIKey(for provider: AIProviderType) -> Bool {
        DeckUserDefaults.aiAPIKeyHints[provider.rawValue] != nil
    }

    /// The last characters of the saved key, for settings to show.
    func apiKeyHint(for provider: AIProviderType) -> String? {
        DeckUserDefaults.aiAPIKeyHints[provider.rawValue]
    }

    private func rememberHint(of key: String, for provider: AIProviderType) {
        var hints = DeckUserDefaults.aiAPIKeyHints
        hints[provider.rawValue] = String(key.suffix(4))
        DeckUserDefaults.aiAPIKeyHints = hints
    }

    @discardableResult
    func deleteAPIKey(for provider: AIProviderType) -> Bool {
        guard let account = accountName(for: provider) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        #if DEBUG
        let status: OSStatus
        if MemOptIsolation.isActive {
            IsolatedKeychain[account] = nil
            status = errSecItemNotFound
        } else {
            status = SecItemDelete(query as CFDictionary)
        }
        #else
        let status = SecItemDelete(query as CFDictionary)
        #endif
        guard status == errSecSuccess || status == errSecItemNotFound else {
            AppLogger.shared.error("AIKeychainService: deleting from the keychain failed status=\(status)")
            return false
        }
        #if DEBUG
        IsolatedKeychain[account] = nil
        #endif
        var hints = DeckUserDefaults.aiAPIKeyHints
        hints[provider.rawValue] = nil
        DeckUserDefaults.aiAPIKeyHints = hints
        return true
    }

    private func accountName(for provider: AIProviderType) -> String? {
        switch provider {
        case .openaiAPI:
            return AIKeychainAccount.openaiAPIKey.rawValue
        case .anthropic:
            return AIKeychainAccount.anthropicAPIKey.rawValue
        case .openRouter:
            return AIKeychainAccount.openRouterAPIKey.rawValue
        case .compatible:
            return AIKeychainAccount.compatibleAPIKey.rawValue
        case .ollama:
            return AIKeychainAccount.localAPIKey.rawValue
        case .chatgpt, .claude, .cursor, .gemini:
            return nil
        }
    }
}
