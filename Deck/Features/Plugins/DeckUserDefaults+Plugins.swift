// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.scriptTimeout.rawValue, defaultValue: 5)
    nonisolated(unsafe) static var scriptTimeout: Int  // seconds

    @UserDefault(key: PrefKey.scriptMaxInputLength.rawValue, defaultValue: 100000)
    nonisolated(unsafe) static var scriptMaxInputLength: Int

    nonisolated static func pluginGrants(for permission: ScriptPlugin.Permission) -> [String: String] {
        guard let data = storage.data(forKey: permission.grantsKey.rawValue),
              let grants = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return grants
    }

    nonisolated static func savePluginGrants(_ grants: [String: String], for permission: ScriptPlugin.Permission) {
        if let data = try? JSONEncoder().encode(grants) {
            storage.set(data, forKey: permission.grantsKey.rawValue)
        }
    }
}

private nonisolated extension ScriptPlugin.Permission {
    var grantsKey: PrefKey {
        switch self {
        case .network: .authorizedNetworkPluginHashes
        case .clipboardWrite: .authorizedClipboardWritePluginHashes
        }
    }
}
