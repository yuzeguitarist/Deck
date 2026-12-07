// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckClipConnection {
    func handleScriptPluginList(id: String, query: String?, limit: Int) async {
        let metadata = AIPluginGeneratorService.shared.listPluginMetadata()
        let filtered: [AIScriptPluginMetadata]
        if let query, !query.isEmpty {
            let token = query.lowercased()
            filtered = metadata.filter { item in
                item.pluginId.lowercased().contains(token)
                    || item.pluginName.lowercased().contains(token)
                    || item.description.lowercased().contains(token)
            }
        } else {
            filtered = metadata
        }

        let selected = Array(filtered.prefix(limit))
        let plugins = selected.map { item in
            scriptPluginMetadataPayload(item) as NSDictionary
        } as NSArray

        var data: [String: Any] = [
            "ok": true,
            "count": selected.count,
            "limit": limit,
            "plugins": plugins
        ]
        if let query {
            data["query"] = query
        } else {
            data["query"] = NSNull()
        }
        sendOk(id: id, data: data)
    }

    func handleScriptPluginRead(id: String, pluginId: String) async {
        do {
            let detail = try AIPluginGeneratorService.shared.readPluginDetail(pluginId: pluginId)
            let files = detail.files.map { file in
                [
                    "path": file.path,
                    "content": file.content,
                    "truncated": file.truncated
                ] as NSDictionary
            } as NSArray

            sendOk(id: id, data: [
                "ok": true,
                "plugin_id": detail.pluginId,
                "plugin_name": detail.pluginName,
                "plugin_path": detail.pluginPath,
                "manifest_json": detail.manifestJSON,
                "files": files
            ])
        } catch {
            sendError(id: id, code: "SCRIPT_PLUGIN_ERROR", message: error.localizedDescription)
        }
    }

    func handleScriptTransformRun(id: String, pluginId: String, input: String) async {
        guard let plugin = ScriptPluginService.shared.plugin(by: pluginId) else {
            sendOk(id: id, data: [
                "ok": false,
                "plugin_id": pluginId,
                "error": NSLocalizedString("插件不存在", comment: "Script plugin does not exist")
            ])
            return
        }

        let networkAuthorized = plugin.isNetworkAuthorized
        guard !plugin.requiresNetwork || networkAuthorized else {
            sendOk(id: id, data: [
                "ok": false,
                "plugin_id": plugin.id,
                "plugin_name": plugin.name,
                "requires_network": true,
                "network_authorized": false,
                "error_code": "NETWORK_PERMISSION_REQUIRED",
                "error": String(
                    format: NSLocalizedString("插件「%@」需要网络权限。请先在脚本插件设置中授权。", comment: "DeckClip socket script plugin run: network permission required"),
                    plugin.name
                )
            ])
            return
        }

        let result = await ScriptPluginService.shared.executeTransformAsync(
            pluginId: plugin.id,
            input: input
        )
        let refreshedPlugin = ScriptPluginService.shared.plugin(by: plugin.id)
        let refreshedNetworkAuthorized = refreshedPlugin?.isNetworkAuthorized ?? networkAuthorized

        if result.success, let output = result.output {
            sendOk(id: id, data: [
                "ok": true,
                "plugin_id": plugin.id,
                "plugin_name": plugin.name,
                "requires_network": plugin.requiresNetwork,
                "network_authorized": refreshedNetworkAuthorized,
                "output": output
            ])
        } else {
            let message = result.error?.trimmingCharacters(in: .whitespacesAndNewlines)
            sendOk(id: id, data: [
                "ok": false,
                "plugin_id": plugin.id,
                "plugin_name": plugin.name,
                "requires_network": plugin.requiresNetwork,
                "network_authorized": refreshedNetworkAuthorized,
                "error": message?.isEmpty == false
                    ? message!
                    : NSLocalizedString("执行失败", comment: "Script execution failed")
            ])
        }
    }

    private func scriptPluginMetadataPayload(_ item: AIScriptPluginMetadata) -> [String: Any] {
        var payload: [String: Any] = [
            "plugin_id": item.pluginId,
            "plugin_name": item.pluginName,
            "description": item.description,
            "version": item.version,
            "main": item.mainFile,
            "requires_network": item.requiresNetwork,
            "plugin_path": item.pluginPath,
            "network_authorized": false
        ]

        if let plugin = ScriptPluginService.shared.plugin(by: item.pluginId) {
            payload["network_authorized"] = plugin.isNetworkAuthorized
            if let scriptHash = plugin.scriptHash {
                payload["script_hash"] = scriptHash
            }
            if let icon = plugin.icon {
                payload["icon"] = icon
            }
        }

        return payload
    }
}
