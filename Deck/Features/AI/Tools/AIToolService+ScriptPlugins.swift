// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension AIToolService {
    func executeListScriptPlugins(_ call: AIToolCall) async -> AIToolExecutionResult {
        let query = call.parameters["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let limit = max(1, min(100, call.parameters["limit"]?.intValue ?? 30))

        let metadata = pluginGeneratorService.listPluginMetadata()
        let filtered: [AIScriptPluginMetadata]
        if query.isEmpty {
            filtered = metadata
        } else {
            let token = query.lowercased()
            filtered = metadata.filter { item in
                item.pluginId.lowercased().contains(token)
                    || item.pluginName.lowercased().contains(token)
                    || item.description.lowercased().contains(token)
            }
        }

        let selected = Array(filtered.prefix(limit))
        let rows: [AIJSONValue] = selected.map { item in
            .object([
                "plugin_id": .string(item.pluginId),
                "plugin_name": .string(item.pluginName),
                "description": .string(item.description),
                "version": .string(item.version),
                "main": .string(item.mainFile),
                "requires_network": .bool(item.requiresNetwork),
                "plugin_path": .string(item.pluginPath)
            ])
        }

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(true),
            "count": .number(Double(selected.count)),
            "plugins": .array(rows)
        ])

        return AIToolExecutionResult(
            toolCall: updated,
            outputText: selected.isEmpty
                ? "未找到匹配的脚本插件。"
                : "已读取 \(selected.count) 个脚本插件元数据。"
        )
    }

    func executeReadScriptPlugin(_ call: AIToolCall) async -> AIToolExecutionResult {
        let pluginId = call.parameters["plugin_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !pluginId.isEmpty else {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("plugin_id 不能为空", comment: "AI tool read plugin error: plugin id empty"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("读取失败：plugin_id 不能为空", comment: "AI tool read plugin failure summary"))
        }

        do {
            let detail = try pluginGeneratorService.readPluginDetail(pluginId: pluginId)
            let fileRows: [AIJSONValue] = detail.files.map { file in
                .object([
                    "path": .string(file.path),
                    "content": .string(file.content),
                    "truncated": .bool(file.truncated)
                ])
            }

            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(true),
                "plugin_id": .string(detail.pluginId),
                "plugin_name": .string(detail.pluginName),
                "plugin_path": .string(detail.pluginPath),
                "manifest_json": .string(detail.manifestJSON),
                "files": .array(fileRows)
            ])

            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(
                    format: NSLocalizedString("已读取插件 %@ 的 %d 个文件内容。", comment: "AI tool read plugin success summary"),
                    detail.pluginName,
                    detail.files.count
                )
            )
        } catch {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(error.localizedDescription)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("读取失败：%@", comment: "AI tool read plugin failed with localized error"), error.localizedDescription)
            )
        }
    }

    func executeRunScriptTransform(_ call: AIToolCall) async -> AIToolExecutionResult {
        let pluginId = call.parameters["plugin_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !pluginId.isEmpty else {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("plugin_id 不能为空", comment: "AI tool run plugin error: plugin id empty"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("执行失败：plugin_id 不能为空", comment: "AI tool run plugin failure: plugin id empty"))
        }

        guard let plugin = ScriptPluginService.shared.plugin(by: pluginId) else {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("插件不存在", comment: "AI tool run plugin error: plugin not found"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("执行失败：插件不存在", comment: "AI tool run plugin failure: plugin not found"))
        }

        let effectiveInput: String
        if let scoped = sourceScope {
            effectiveInput = scoped.content
        } else {
            guard let input = call.parameters["input"]?.stringValue else {
                var updated = call
                updated.approved = false
                updated.result = .object([
                    "ok": .bool(false),
                        "error": .string(NSLocalizedString("input 不能为空", comment: "AI tool run plugin error: input empty"))
                    ])
                return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("执行失败：input 不能为空", comment: "AI tool run plugin failure: input empty"))
            }
            effectiveInput = input
        }

        var preparedCall = call
        preparedCall.parameters["plugin_id"] = .string(plugin.id)
        preparedCall.parameters["plugin_name"] = .string(plugin.name)
        preparedCall.parameters["requires_network"] = .bool(plugin.requiresNetwork)
        preparedCall.parameters["network_authorized"] = .bool(plugin.isNetworkAuthorized)
        preparedCall.parameters["input_preview"] = .string(String(effectiveInput.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxToolSnippetCharacters)))
        if let scoped = sourceScope {
            preparedCall.parameters["source_item_id"] = .number(Double(scoped.itemID))
            preparedCall.parameters["source_item_type"] = .string(scoped.type)
            preparedCall.parameters["source_item_app"] = .string(scoped.appName)
            preparedCall.parameters["smart_rule_scoped_input"] = .bool(true)
        }

        // Network-permission plugins need user authorization first, then run. (Smart Rules never auto-authorize, to avoid silently opening network access.)
        if plugin.requiresNetwork && !plugin.isNetworkAuthorized {
            if isSmartRuleMode {
                let hint = String(
                    format: NSLocalizedString("插件「%@」需要网络权限。请在脚本插件设置中手动授权后再运行 Smart Rule。", comment: "Smart rule: plugin needs manual network permission"),
                    plugin.name
                )
                var updated = preparedCall
                updated.approved = false
                updated.result = .object([
                    "ok": .bool(false),
                    "error": .string(hint)
                ])
                return AIToolExecutionResult(toolCall: updated, outputText: hint)
            }
            let approved = await mayRun(preparedCall, risk: .destroys)
            guard approved else {
                var updated = preparedCall
                updated.approved = false
                updated.result = .object([
                    "ok": .bool(false),
                    "denied": .bool(true),
                    "error": .string(NSLocalizedString("用户拒绝网络权限授权", comment: "AI tool run plugin: user denied network permission"))
                ])
                return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("已取消执行：未获得网络权限授权。", comment: "AI tool run plugin cancelled due to denied network permission"))
            }
            ScriptPluginService.shared.authorizeNetworkPermission(for: plugin.id)
        }

        let result = await ScriptPluginService.shared.executeTransformAsync(
            pluginId: plugin.id,
            input: effectiveInput
        )

        let networkAuthorized = ScriptPluginService.shared.plugin(by: plugin.id)?.isNetworkAuthorized ?? plugin.isNetworkAuthorized

        if result.success, let output = result.output {
            var updated = preparedCall
            updated.approved = true
            updated.result = .object([
                "ok": .bool(true),
                "plugin_id": .string(plugin.id),
                "plugin_name": .string(plugin.name),
                "requires_network": .bool(plugin.requiresNetwork),
                "network_authorized": .bool(networkAuthorized),
                "output": .string(output)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("脚本插件执行成功：%@", comment: "AI tool run plugin success summary"), plugin.name)
            )
        } else {
            let message = result.error?.trimmingCharacters(in: .whitespacesAndNewlines)
            var updated = preparedCall
            updated.approved = true
            updated.result = .object([
                "ok": .bool(false),
                "plugin_id": .string(plugin.id),
                "plugin_name": .string(plugin.name),
                "requires_network": .bool(plugin.requiresNetwork),
                "network_authorized": .bool(networkAuthorized),
                "error": .string(message?.isEmpty == false ? message! : NSLocalizedString("执行失败", comment: "AI tool run plugin generic failure"))
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(
                    format: NSLocalizedString("脚本插件执行失败：%@", comment: "AI tool run plugin failure summary"),
                    message?.isEmpty == false ? message! : NSLocalizedString("执行失败", comment: "AI tool run plugin generic failure")
                )
            )
        }
    }

    func executeGenerateScriptPlugin(_ call: AIToolCall) async -> AIToolExecutionResult {
        if isSmartRuleMode {
            return smartRuleBlockedResult(
                for: call,
                error: NSLocalizedString("Smart Rule 模式禁止创建脚本插件", comment: "AI tool Smart Rule restriction: create plugin blocked"),
                outputText: NSLocalizedString("已拦截：Smart Rule 模式下不能创建脚本插件。", comment: "AI tool Smart Rule restriction summary for create plugin")
            )
        }

        let draft: AIPluginInstallDraft
        do {
            draft = try pluginGeneratorService.prepareDraft(parameters: call.parameters)
        } catch {
            return pluginToolFailureResult(
                for: call,
                approved: false,
                action: NSLocalizedString("创建", comment: "AI tool plugin action: create"),
                error: error,
                stage: "prepare"
            )
        }

        var approvalCall = call
        approvalCall.parameters["plugin_id"] = .string(draft.pluginId)
        approvalCall.parameters["plugin_name"] = .string(draft.pluginName)
        approvalCall.parameters["requires_network"] = .bool(draft.requiresNetwork)
        approvalCall.parameters["overwrite"] = .bool(draft.overwrite)

        do {
            _ = try pluginGeneratorService.preflightInstallDraft(draft)
        } catch {
            return pluginToolFailureResult(
                for: approvalCall,
                approved: false,
                action: NSLocalizedString("创建", comment: "AI tool plugin action: create"),
                error: error,
                stage: "preflight"
            )
        }

        let approved = await mayRun(approvalCall, risk: draft.overwrite ? .destroys : .changes)
        guard approved else {
            var updated = approvalCall
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "denied": .bool(true),
                "error": .string(NSLocalizedString("用户取消添加脚本插件", comment: "AI tool create plugin cancelled by user"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("已取消添加 JavaScript 脚本插件。", comment: "AI tool create plugin cancelled summary"))
        }

        do {
            let installResult = try pluginGeneratorService.install(draft)
            var updated = approvalCall
            updated.approved = true
            updated.result = .object([
                "ok": .bool(true),
                "plugin_id": .string(installResult.pluginId),
                "plugin_name": .string(installResult.pluginName),
                "plugin_path": .string(installResult.pluginPath),
                "requires_network": .bool(installResult.requiresNetwork),
                "overwritten": .bool(installResult.overwritten)
            ])

            let suffix = installResult.requiresNetwork
                ? NSLocalizedString("（已声明网络权限，仍需在插件设置里手动授权）", comment: "AI tool create plugin success suffix for network permission")
                : ""
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("脚本插件创建成功：%@%@", comment: "AI tool create plugin success summary"), installResult.pluginName, suffix)
            )
        } catch {
            return pluginToolFailureResult(
                for: approvalCall,
                approved: true,
                action: NSLocalizedString("创建", comment: "AI tool plugin action: create"),
                error: error,
                stage: "install"
            )
        }
    }

    func executeModifyScriptPlugin(_ call: AIToolCall) async -> AIToolExecutionResult {
        if isSmartRuleMode {
            return smartRuleBlockedResult(
                for: call,
                error: NSLocalizedString("Smart Rule 模式禁止修改脚本插件", comment: "AI tool Smart Rule restriction: modify plugin blocked"),
                outputText: NSLocalizedString("已拦截：Smart Rule 模式下不能修改脚本插件。", comment: "AI tool Smart Rule restriction summary for modify plugin")
            )
        }

        let draft: AIPluginPatchDraft
        do {
            draft = try pluginGeneratorService.preparePatchDraft(parameters: call.parameters)
        } catch {
            return pluginToolFailureResult(
                for: call,
                approved: false,
                action: NSLocalizedString("修改", comment: "AI tool plugin action: modify"),
                error: error,
                stage: "prepare"
            )
        }

        var approvalCall = call
        approvalCall.parameters["plugin_id"] = .string(draft.pluginId)
        approvalCall.parameters["plugin_name"] = .string(draft.pluginName)
        approvalCall.parameters["touched_files"] = .array(draft.touchedFiles.map { .string($0) })
        approvalCall.parameters["patch_preview"] = .string(patchPreview(from: draft.patch))

        do {
            _ = try pluginGeneratorService.preflightPatchDraft(draft)
        } catch {
            return pluginToolFailureResult(
                for: approvalCall,
                approved: false,
                action: NSLocalizedString("修改", comment: "AI tool plugin action: modify"),
                error: error,
                stage: "preflight"
            )
        }

        let approved = await mayRun(approvalCall, risk: .changes)
        guard approved else {
            var updated = approvalCall
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "denied": .bool(true),
                "error": .string(NSLocalizedString("用户取消修改脚本插件", comment: "AI tool modify plugin cancelled by user"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("已取消修改 JavaScript 脚本插件。", comment: "AI tool modify plugin cancelled summary"))
        }

        do {
            let patchResult = try pluginGeneratorService.applyPatch(draft)
            var updated = approvalCall
            updated.approved = true
            updated.result = .object([
                "ok": .bool(true),
                "plugin_id": .string(patchResult.pluginId),
                "plugin_name": .string(patchResult.pluginName),
                "plugin_path": .string(patchResult.pluginPath),
                "modified_files": .array(patchResult.modifiedFiles.map { .string($0) }),
                "added_files": .array(patchResult.addedFiles.map { .string($0) }),
                "deleted_files": .array(patchResult.deletedFiles.map { .string($0) })
            ])

            let summary = patchSummary(
                modified: patchResult.modifiedFiles.count,
                added: patchResult.addedFiles.count,
                deleted: patchResult.deletedFiles.count
            )
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("脚本插件修改成功：%@（%@）", comment: "AI tool modify plugin success summary"), patchResult.pluginName, summary)
            )
        } catch {
            return pluginToolFailureResult(
                for: approvalCall,
                approved: true,
                action: NSLocalizedString("修改", comment: "AI tool plugin action: modify"),
                error: error,
                stage: "apply"
            )
        }
    }

    func executeDeleteScriptPlugin(_ call: AIToolCall) async -> AIToolExecutionResult {
        if isSmartRuleMode {
            return smartRuleBlockedResult(
                for: call,
                error: NSLocalizedString("Smart Rule 模式禁止删除脚本插件", comment: "AI tool Smart Rule restriction: delete plugin blocked"),
                outputText: NSLocalizedString("已拦截：Smart Rule 模式下不能删除脚本插件。", comment: "AI tool Smart Rule restriction summary for delete plugin")
            )
        }

        let draft: AIPluginDeleteDraft
        do {
            draft = try pluginGeneratorService.prepareDeleteDraft(parameters: call.parameters)
        } catch {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(error.localizedDescription)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("删除失败：%@", comment: "AI tool delete plugin failed with localized error"), error.localizedDescription)
            )
        }

        var approvalCall = call
        approvalCall.parameters["plugin_id"] = .string(draft.pluginId)
        approvalCall.parameters["plugin_name"] = .string(draft.pluginName)
        approvalCall.parameters["plugin_path"] = .string(draft.pluginPath)

        let approved = await mayRun(approvalCall, risk: .destroys)
        guard approved else {
            var updated = approvalCall
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "denied": .bool(true),
                "error": .string(NSLocalizedString("用户取消删除脚本插件", comment: "AI tool delete plugin cancelled by user"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("已取消删除 JavaScript 脚本插件。", comment: "AI tool delete plugin cancelled summary"))
        }

        do {
            let deleteResult = try pluginGeneratorService.deletePlugin(draft)
            var updated = approvalCall
            updated.approved = true
            updated.result = .object([
                "ok": .bool(true),
                "plugin_id": .string(deleteResult.pluginId),
                "plugin_name": .string(deleteResult.pluginName),
                "plugin_path": .string(deleteResult.pluginPath)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("脚本插件删除成功：%@", comment: "AI tool delete plugin success summary"), deleteResult.pluginName)
            )
        } catch {
            var updated = approvalCall
            updated.approved = true
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(error.localizedDescription)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("删除失败：%@", comment: "AI tool delete plugin failed with localized error"), error.localizedDescription)
            )
        }
    }

    private func patchPreview(from patch: String) -> String {
        let lines = patch
            .split(separator: "\n", omittingEmptySubsequences: false)
            .prefix(12)
            .map(String.init)
        if lines.count < patch.split(separator: "\n", omittingEmptySubsequences: false).count {
            return lines.joined(separator: "\n") + "\n..."
        }
        return lines.joined(separator: "\n")
    }

    private func patchSummary(modified: Int, added: Int, deleted: Int) -> String {
        String(
            format: NSLocalizedString("修改 %d 个，新增 %d 个，删除 %d 个文件", comment: "AI tool patch summary counts"),
            modified,
            added,
            deleted
        )
    }

    private func pluginToolFailureResult(
        for call: AIToolCall,
        approved: Bool,
        action: String,
        error: Error,
        stage: String
    ) -> AIToolExecutionResult {
        var updated = call
        updated.approved = approved
        updated.result = pluginFailureResultPayload(error: error, stage: stage)
        return AIToolExecutionResult(
            toolCall: updated,
            outputText: String(
                format: NSLocalizedString("%@失败：%@", comment: "AI tool plugin action failed with localized error"),
                action,
                error.localizedDescription
            )
        )
    }

    private func pluginFailureResultPayload(error: Error, stage: String) -> AIJSONValue {
        var object: [String: AIJSONValue] = [
            "ok": .bool(false),
            "stage": .string(stage),
            "error": .string(error.localizedDescription)
        ]

        if let pluginError = error as? AIPluginGeneratorError,
           let report = pluginError.diagnosticReport {
            object["blocking"] = .bool(report.hasBlockingIssues)
            object["error_count"] = .number(Double(report.errorCount))
            object["warning_count"] = .number(Double(report.warningCount))
            object["diagnostics"] = .array(report.diagnostics.map { diagnostic in
                var item: [String: AIJSONValue] = [
                    "file": .string(diagnostic.file),
                    "severity": .string(diagnostic.severity.rawValue),
                    "code": .string(diagnostic.code),
                    "message": .string(diagnostic.message),
                    "source": .string(diagnostic.source)
                ]
                if let line = diagnostic.line {
                    item["line"] = .number(Double(line))
                }
                if let column = diagnostic.column {
                    item["column"] = .number(Double(column))
                }
                return .object(item)
            })
            object["summary"] = .string(report.summary)
            object["next_action"] = .string("fix_and_retry")
        }

        return .object(object)
    }
}
