// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// MARK: - Script Plugin Model

nonisolated struct ScriptPlugin: Identifiable, Codable, Sendable {
    let id: String
    let name: String
    let description: String?
    let author: String?
    let version: String?
    let scriptPath: String
    let scriptHash: String?
    let icon: String?
    let requiresNetwork: Bool

    init(
        id: String,
        name: String,
        description: String?,
        author: String?,
        version: String?,
        scriptPath: String,
        scriptHash: String? = nil,
        icon: String?,
        requiresNetwork: Bool
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.author = author
        self.version = version
        self.scriptPath = scriptPath
        self.scriptHash = scriptHash
        self.icon = icon
        self.requiresNetwork = requiresNetwork
    }

    var displayName: String {
        name
    }

    var displayIcon: String {
        icon ?? "scroll"
    }

    var isNetworkAuthorized: Bool {
        guard requiresNetwork else { return false }
        return DeckUserDefaults.isNetworkPluginAuthorized(pluginId: id, scriptHash: scriptHash)
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case description
        case author
        case version
        case scriptPath
        case scriptHash
        case icon
        case requiresNetwork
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
    }
}

// MARK: - Script Execution Result

struct ScriptResult: Sendable {
    let success: Bool
    let output: String?
    let error: String?
}
