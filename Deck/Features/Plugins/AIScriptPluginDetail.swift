// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

struct AIScriptPluginMetadata: Sendable {
    let pluginId: String
    let pluginName: String
    let description: String
    let version: String
    let mainFile: String
    let requiresNetwork: Bool
    let pluginPath: String
}

struct AIScriptPluginFileDetail: Sendable {
    let path: String
    let content: String
    let truncated: Bool
}

struct AIScriptPluginDetail: Sendable {
    let pluginId: String
    let pluginName: String
    let pluginPath: String
    let manifestJSON: String
    let files: [AIScriptPluginFileDetail]
}
