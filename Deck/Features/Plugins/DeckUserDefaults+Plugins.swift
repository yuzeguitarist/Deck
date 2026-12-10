// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.scriptTimeout.rawValue, defaultValue: 5)
    nonisolated(unsafe) static var scriptTimeout: Int  // seconds

    @UserDefault(key: PrefKey.scriptMaxInputLength.rawValue, defaultValue: 100000)
    nonisolated(unsafe) static var scriptMaxInputLength: Int

    nonisolated(unsafe) static var authorizedNetworkPluginHashes: [String: String] {
        get {
            guard let data = UserDefaults.standard.data(forKey: PrefKey.authorizedNetworkPluginHashes.rawValue),
                  let mapping = try? JSONDecoder().decode([String: String].self, from: data) else {
                return [:]
            }
            return mapping
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: PrefKey.authorizedNetworkPluginHashes.rawValue)
            }
        }
    }

    /// Strict hash-bound network authorization (D03 / CLI-04): modifying a script invalidates its grant.
    nonisolated static func isNetworkPluginAuthorized(pluginId: String, scriptHash: String?) -> Bool {
        PluginPermissionPolicy.isPersistedHashAuthorized(
            pluginId: pluginId,
            scriptHash: scriptHash,
            authorizedHashes: authorizedNetworkPluginHashes
        )
    }

    nonisolated static func isNetworkPluginModifiedSinceAuthorization(pluginId: String, scriptHash: String?) -> Bool {
        PluginPermissionPolicy.isHashModified(
            pluginId: pluginId,
            scriptHash: scriptHash,
            authorizedHashes: authorizedNetworkPluginHashes
        )
    }

    nonisolated static func authorizeNetworkPlugin(pluginId: String, scriptHash: String?) {
        guard let scriptHash = scriptHash?.trimmingCharacters(in: .whitespacesAndNewlines),
              !scriptHash.isEmpty else { return }

        var hashes = authorizedNetworkPluginHashes
        hashes[pluginId] = scriptHash.lowercased()
        authorizedNetworkPluginHashes = hashes
    }

    nonisolated static func revokeNetworkPlugin(pluginId: String) {
        var hashes = authorizedNetworkPluginHashes
        hashes.removeValue(forKey: pluginId)
        authorizedNetworkPluginHashes = hashes
    }
}
