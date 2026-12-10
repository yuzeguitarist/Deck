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
                ? "No script plugin matches."
                : "Script plugins: \(selected.count)"
        )
    }

    func executeReadScriptPlugin(_ call: AIToolCall) async -> AIToolExecutionResult {
        let pluginId = call.parameters["plugin_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !pluginId.isEmpty else {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string("plugin_id cannot be empty")
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: "Read failed: plugin_id cannot be empty")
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
                    format: "Plugin %@: read contents of %d files.",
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
                outputText: String(format: "Reading failed: %@", error.localizedDescription)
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
                "error": .string("plugin_id cannot be empty")
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: "Execution failed: plugin_id cannot be empty")
        }

        guard let plugin = ScriptPluginService.shared.plugin(by: pluginId) else {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string("Plugin doesn't exist")
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: "Execution failed: plugin not found")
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
                        "error": .string("input can't be empty")
                    ])
                return AIToolExecutionResult(toolCall: updated, outputText: "Execution failed: input cannot be empty")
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

        // Network-permission plugins need user approval first, then run.
        // Chat approvals are strictly ephemeral and pinned to the exact script hash (AI-08).
        var ephemeralApprovedHash: String?
        if plugin.requiresNetwork && !plugin.isNetworkAuthorized {
            if isSmartRuleMode {
                let hint = String(
                    format: "The plugin “%@” needs network access, which the person has to allow in Settings > Script Plugins first.",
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
            guard let hash = plugin.scriptHash, !hash.isEmpty else {
                return denied(preparedCall)
            }
            // Scoped to this exact plugin ID + script hash for this turn or conversation only.
            let approved = await mayRun(preparedCall, risk: .destroys, scope: " \(plugin.id) \(hash)")
            guard approved else { return denied(preparedCall) }
            ephemeralApprovedHash = hash
        }

        let result = await ScriptPluginService.shared.executeTransformAsync(
            pluginId: plugin.id,
            input: effectiveInput,
            ephemeralApprovedHash: ephemeralApprovedHash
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
                outputText: String(format: "Script plugin ran: %@", plugin.name)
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
                "error": .string(message?.isEmpty == false ? message! : "The script plugin failed")
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(
                    format: "The script plugin failed: %@",
                    message?.isEmpty == false ? message! : "The script plugin failed"
                )
            )
        }
    }

    func executeGenerateScriptPlugin(_ call: AIToolCall) async -> AIToolExecutionResult {
        if isSmartRuleMode {
            return smartRuleBlockedResult(
                for: call,
                error: "Smart Rule mode cannot create script plugins.",
                outputText: "Blocked: cannot create script plugins in Smart Rule mode."
            )
        }

        let draft: AIPluginInstallDraft
        do {
            draft = try pluginGeneratorService.prepareDraft(parameters: call.parameters)
        } catch {
            return pluginToolFailureResult(
                for: call,
                approved: false,
                action: "Creating",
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
                action: "Creating",
                error: error,
                stage: "preflight"
            )
        }

        let approved = await mayRun(approvalCall, risk: draft.overwrite ? .destroys : .changes)
        guard approved else { return denied(approvalCall) }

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
                ? " (It asks for network access, which the person has to allow in Settings > Script Plugins.)"
                : ""
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: "Script plugin created: %@%@", installResult.pluginName, suffix)
            )
        } catch {
            return pluginToolFailureResult(
                for: approvalCall,
                approved: true,
                action: "Creating",
                error: error,
                stage: "install"
            )
        }
    }

    func executeModifyScriptPlugin(_ call: AIToolCall) async -> AIToolExecutionResult {
        if isSmartRuleMode {
            return smartRuleBlockedResult(
                for: call,
                error: "Smart Rule mode cannot modify script plugins.",
                outputText: "Blocked: cannot modify script plugins in Smart Rule mode."
            )
        }

        let draft: AIPluginPatchDraft
        do {
            draft = try pluginGeneratorService.preparePatchDraft(parameters: call.parameters)
        } catch {
            return pluginToolFailureResult(
                for: call,
                approved: false,
                action: "Changing",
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
                action: "Changing",
                error: error,
                stage: "preflight"
            )
        }

        let deletesFiles = draft.operations.contains { if case .delete = $0 { true } else { false } }
        let approved = await mayRun(approvalCall, risk: deletesFiles ? .destroys : .changes)
        guard approved else { return denied(approvalCall) }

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
                outputText: String(format: "Script plugin updated: %@ (%@)", patchResult.pluginName, summary)
            )
        } catch {
            return pluginToolFailureResult(
                for: approvalCall,
                approved: true,
                action: "Changing",
                error: error,
                stage: "apply"
            )
        }
    }

    func executeDeleteScriptPlugin(_ call: AIToolCall) async -> AIToolExecutionResult {
        if isSmartRuleMode {
            return smartRuleBlockedResult(
                for: call,
                error: "Smart Rule mode cannot delete script plugins.",
                outputText: "Blocked: cannot delete script plugins in Smart Rule mode."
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
                outputText: String(format: "Delete failed: %@", error.localizedDescription)
            )
        }

        var approvalCall = call
        approvalCall.parameters["plugin_id"] = .string(draft.pluginId)
        approvalCall.parameters["plugin_name"] = .string(draft.pluginName)
        approvalCall.parameters["plugin_path"] = .string(draft.pluginPath)

        let approved = await mayRun(approvalCall, risk: .destroys)
        guard approved else { return denied(approvalCall) }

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
                outputText: String(format: "Script plugin deleted: %@", deleteResult.pluginName)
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
                outputText: String(format: "Delete failed: %@", error.localizedDescription)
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
            format: "Modified %1$d, added %2$d, deleted %3$d files",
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
                format: "%@ failed: %@",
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
