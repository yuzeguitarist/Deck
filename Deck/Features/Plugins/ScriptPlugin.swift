// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

// MARK: - Script Plugin Model

nonisolated struct ScriptPlugin: Identifiable, Sendable {
    enum Permission: CaseIterable, Sendable {
        case network, clipboardWrite
    }

    let id: String
    let name: String
    let description: String?
    let author: String?
    let version: String?
    let scriptPath: String
    let script: String
    let scriptHash: String?
    let icon: String?
    let permissions: Set<Permission>

    init(id: String, manifest: ScriptManifest, scriptPath: String, script: String) {
        self.id = id
        name = manifest.name
        description = manifest.description
        author = manifest.author
        version = manifest.version
        icon = manifest.icon
        permissions = manifest.permissions?.requested ?? []
        self.scriptPath = scriptPath
        // The grant and the runner always see the same immutable script, including during reloads.
        self.script = script
        scriptHash = permissions.isEmpty ? nil : Data(script.utf8).sha256Hex
    }

    var displayName: String {
        name
    }

    var displayIcon: String {
        icon ?? "scroll"
    }

    var requiresNetwork: Bool { permissions.contains(.network) }
    var isNetworkAuthorized: Bool { isAuthorized(.network) }

    var clipboardWriteStatus: String? {
        guard permissions.contains(.clipboardWrite) else { return nil }
        return isAuthorized(.clipboardWrite)
            ? NSLocalizedString("已允许写入剪贴板", comment: "Script plugins: clipboard write authorized")
            : NSLocalizedString("未允许写入剪贴板", comment: "Script plugins: clipboard write not authorized")
    }

    func isAuthorized(_ permission: Permission) -> Bool {
        permissions.contains(permission) && PluginPermissionPolicy.isPersistedHashAuthorized(
            pluginId: id,
            scriptHash: scriptHash,
            authorizedHashes: ScriptPluginService.shared.authorizedHashes(for: permission)
        )
    }
}

/// Script manifest format (manifest.json)
nonisolated struct ScriptManifest: Codable, Sendable {
    let name: String
    let description: String?
    let author: String?
    let version: String?
    let main: String
    let icon: String?
    let permissions: ScriptPermissions?

    struct ScriptPermissions: Codable, Sendable {
        let network: Bool?
        let clipboardWrite: Bool?

        var requested: Set<ScriptPlugin.Permission> {
            var permissions: Set<ScriptPlugin.Permission> = []
            if network == true { permissions.insert(.network) }
            if clipboardWrite == true { permissions.insert(.clipboardWrite) }
            return permissions
        }
    }
}

// MARK: - Script Execution Result

struct ScriptResult: Sendable {
    let success: Bool
    let output: String?
    let error: String?
    var clipboardWrite: (pluginId: String, scriptHash: String, text: String)?

    /// Permissions can be revoked while the plugin is running.
    var authorizedClipboardText: String? {
        guard let clipboardWrite,
              let plugin = ScriptPluginService.shared.plugin(by: clipboardWrite.pluginId),
              plugin.scriptHash == clipboardWrite.scriptHash,
              plugin.isAuthorized(.clipboardWrite) else { return nil }
        return clipboardWrite.text
    }
}
