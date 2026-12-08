// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckClipCommands {
    static let plugins: [String: Command] = [
        "script.plugins.list": { request in
            let query = request.string("query")
            let limit = request.integer("limit", default: 30, in: 1...100)
            let words = query?.lowercased()
            let found = AIPluginGeneratorService.shared.listPluginMetadata().filter { plugin in
                guard let words else { return true }
                return [plugin.pluginId, plugin.pluginName, plugin.description].contains { $0.lowercased().contains(words) }
            }
            return [
                "ok": true, "count": min(found.count, limit), "limit": limit, "query": query ?? NSNull(),
                "plugins": found.prefix(limit).map(metadata)
            ]
        },
        "script.plugin.read": { request in
            let detail = try AIPluginGeneratorService.shared.readPluginDetail(pluginId: try request.requiredString("plugin_id"))
            return [
                "ok": true, "plugin_id": detail.pluginId, "plugin_name": detail.pluginName, "plugin_path": detail.pluginPath,
                "manifest_json": detail.manifestJSON,
                "files": detail.files.map { ["path": $0.path, "content": $0.content, "truncated": $0.truncated] }
            ]
        },
        "script.transform.run": runPlugin
    ]

    private static func runPlugin(_ request: DeckClipRequest) async throws -> [String: Any] {
        let id = try request.requiredString("plugin_id")
        guard let input = request.text("input") else { throw DeckClipRefusal.badRequest("input is required") }
        let plugins = ScriptPluginService.shared
        guard let plugin = plugins.plugin(by: id) else {
            return ["ok": false, "plugin_id": id, "error": NSLocalizedString("找不到此插件。", comment: "Script plugin does not exist")]
        }
        var reply: [String: Any] = [
            "plugin_id": plugin.id, "plugin_name": plugin.name, "requires_network": plugin.requiresNetwork,
            "network_authorized": plugin.isNetworkAuthorized
        ]
        guard !plugin.requiresNetwork || plugin.isNetworkAuthorized else {
            reply["ok"] = false
            reply["error_code"] = "NETWORK_PERMISSION_REQUIRED"
            reply["error"] = String(
                format: NSLocalizedString("插件“%@”需要访问网络。请在脚本插件设置中允许。", comment: "DeckClip socket script plugin run: network permission required"),
                plugin.name)
            return reply
        }
        let result = await plugins.executeTransformAsync(pluginId: plugin.id, input: input)
        reply["network_authorized"] = plugins.plugin(by: plugin.id)?.isNetworkAuthorized ?? plugin.isNetworkAuthorized
        if result.success, let output = result.output {
            reply["ok"] = true
            reply["output"] = output
        } else {
            let message = result.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            reply["ok"] = false
            reply["error"] = message.isEmpty ? NSLocalizedString("执行失败", comment: "Script execution failed") : message
        }
        return reply
    }

    private static func metadata(_ item: AIScriptPluginMetadata) -> [String: Any] {
        let plugin = ScriptPluginService.shared.plugin(by: item.pluginId)
        var fields: [String: Any] = [
            "plugin_id": item.pluginId, "plugin_name": item.pluginName, "description": item.description, "version": item.version,
            "main": item.mainFile, "requires_network": item.requiresNetwork, "plugin_path": item.pluginPath,
            "network_authorized": plugin?.isNetworkAuthorized ?? false
        ]
        fields["script_hash"] = plugin?.scriptHash
        fields["icon"] = plugin?.icon
        return fields
    }
}
