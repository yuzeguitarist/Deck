// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.scriptTimeout.rawValue, defaultValue: 5)
    nonisolated(unsafe) static var scriptTimeout: Int  // seconds

    @UserDefault(key: PrefKey.scriptMaxInputLength.rawValue, defaultValue: 100000)
    nonisolated(unsafe) static var scriptMaxInputLength: Int

    nonisolated(unsafe) static var authorizedNetworkPlugins: [String] {
        get {
            UserDefaults.standard.stringArray(forKey: PrefKey.authorizedNetworkPlugins.rawValue) ?? []
        }
        set {
            UserDefaults.standard.set(newValue, forKey: PrefKey.authorizedNetworkPlugins.rawValue)
        }
    }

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

    nonisolated static func isNetworkPluginAuthorized(pluginId: String, scriptHash: String?) -> Bool {
        guard let scriptHash = scriptHash?.trimmingCharacters(in: .whitespacesAndNewlines),
              !scriptHash.isEmpty else {
            return false
        }

        let hashes = authorizedNetworkPluginHashes
        if let stored = hashes[pluginId] {
            if stored == scriptHash {
                return true
            }

            // Same plugin ID was authorized before: re-bind to the changed script's hash.
            var updated = hashes
            updated[pluginId] = scriptHash
            authorizedNetworkPluginHashes = updated
            return true
        }

        // One-time legacy migration: only when hash-bound entry does not exist.
        if authorizedNetworkPlugins.contains(pluginId) {
            var updated = hashes
            updated[pluginId] = scriptHash
            authorizedNetworkPluginHashes = updated

            var legacy = authorizedNetworkPlugins
            legacy.removeAll { $0 == pluginId }
            authorizedNetworkPlugins = legacy
            return true
        }

        return false
    }

    nonisolated static func authorizeNetworkPlugin(pluginId: String, scriptHash: String?) {
        guard let scriptHash = scriptHash?.trimmingCharacters(in: .whitespacesAndNewlines),
              !scriptHash.isEmpty else { return }

        var hashes = authorizedNetworkPluginHashes
        hashes[pluginId] = scriptHash
        authorizedNetworkPluginHashes = hashes

        // Cleanup legacy list once hash-bound authorization is stored.
        var legacy = authorizedNetworkPlugins
        legacy.removeAll { $0 == pluginId }
        authorizedNetworkPlugins = legacy
    }

    nonisolated static func revokeNetworkPlugin(pluginId: String) {
        var hashes = authorizedNetworkPluginHashes
        hashes.removeValue(forKey: pluginId)
        authorizedNetworkPluginHashes = hashes

        var legacy = authorizedNetworkPlugins
        legacy.removeAll { $0 == pluginId }
        authorizedNetworkPlugins = legacy
    }
}
