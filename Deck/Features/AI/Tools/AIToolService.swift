// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Execute AI tool calls (search / write / delete)

import Foundation

private enum AIToolExecutionStrategy: Equatable {
    case concurrentReadOnly
    case serial
}

private struct AIToolExecutionBatch {
    let strategy: AIToolExecutionStrategy
    var toolCalls: [AIToolCall]
}

private extension AIToolExecutionBatch {
    var strategyLabel: String {
        switch strategy {
        case .concurrentReadOnly:
            return "concurrentReadOnly"
        case .serial:
            return "serial"
        }
    }

    var toolNamesForLogging: String {
        toolCalls.map(\.tool).joined(separator: ",")
    }
}

final class AIToolService: @unchecked Sendable {
    static let shared = AIToolService()
    let pluginGeneratorService = AIPluginGeneratorService.shared
    let smartRuleService = SmartRuleService.shared
    private let skillRuntimeService = AISkillRuntimeService.shared
    let memoryService = AIMemoryService.shared
    let contextNoteService = AIContextNoteService.shared
    let webToolService = WebToolService.shared
    let maxToolSnippetCharacters = 2500
    let maxWebContentCharacters = 30000

    /// Tools the person allowed for the rest of a chat, by chat.
    var toolsAllowedInChat: [UUID: Set<String>] = [:]

    #if DEBUG
    // Existing XCTest fixtures can inject approval when calling execute directly.
    var approvalHandler: AIToolApprovalHandler?
    #endif

    private init() {}

    func withExecutionContext<T>(
        _ context: AIToolExecutionContext?,
        operation: () async throws -> T
    ) async rethrows -> T {
        try await AIToolExecutionContextScope.$current.withValue(context) {
            try await operation()
        }
    }

    /// The context tools run in from the current task, for work that runs them later elsewhere.
    static var currentExecutionContext: AIToolExecutionContext? {
        AIToolExecutionContextScope.current
    }

    /// Whether calls of `toolName` only read, so several can run at once.
    func runsConcurrently(_ toolName: String) -> Bool {
        executionStrategy(for: AIToolCall(tool: toolName, parameters: [:])) == .concurrentReadOnly
    }

    func execute(_ toolCall: AIToolCall) async -> AIToolExecutionResult {
        switch toolCall.tool {
        case "search_clipboard":
            return await executeSearch(toolCall)
        case "read_clipboard":
            return await executeRead(toolCall)
        case "update_clipboard":
            return await executeUpdate(toolCall)
        case "copy_to_pasteboard":
            return await executeCopy(toolCall)
        case "queue_clipboard":
            return await executeQueue(toolCall)
        case "clipboard_stats":
            return await executeStatistics(toolCall)
        case "list_tags":
            return await executeListTags(toolCall)
        case "transform_text":
            return await executeTransform(toolCall)
        case "list_templates":
            return await executeListTemplates(toolCall)
        case "save_template":
            return await executeSaveTemplate(toolCall)
        case "write_clipboard":
            return await executeWrite(toolCall)
        case "delete_clipboard":
            return await executeDelete(toolCall)
        case "list_script_plugins":
            return await executeListScriptPlugins(toolCall)
        case "read_script_plugin":
            return await executeReadScriptPlugin(toolCall)
        case "read_skill_detail":
            return await executeReadSkillDetail(toolCall)
        case "record_memory":
            return await executeRecordMemory(toolCall)
        case "delete_memory":
            return await executeDeleteMemory(toolCall)
        case "save_session_context":
            return await executeSaveSessionContext(toolCall)
        case "read_session_context":
            return await executeReadSessionContext(toolCall)
        case "delete_session_context":
            return await executeDeleteSessionContext(toolCall)
        case "run_script_transform":
            return await executeRunScriptTransform(toolCall)
        case "generate_script_plugin":
            return await executeGenerateScriptPlugin(toolCall)
        case "modify_script_plugin":
            return await executeModifyScriptPlugin(toolCall)
        case "delete_script_plugin":
            return await executeDeleteScriptPlugin(toolCall)
        case "generate_smart_rule":
            return await executeGenerateSmartRule(toolCall)
        case "list_smart_rules":
            return await executeListSmartRules(toolCall)
        case "read_smart_rule":
            return await executeReadSmartRule(toolCall)
        case "modify_smart_rule":
            return await executeModifySmartRule(toolCall)
        case "delete_smart_rule":
            return await executeDeleteSmartRule(toolCall)
        case "web_search":
            return await executeWebSearch(toolCall)
        case "web_fetch":
            return await executeWebFetch(toolCall)
        default:
            return failed(toolCall, "There is no tool called \(toolCall.tool).")
        }
    }

    func executeBatch(
        _ toolCalls: [AIToolCall],
        onProgress: (@Sendable (AIToolExecutionResult) async -> Void)? = nil
    ) async throws -> [AIToolExecutionResult] {
        try Task.checkCancellation()
        guard !toolCalls.isEmpty else { return [] }

        var orderedResults: [AIToolExecutionResult] = []
        orderedResults.reserveCapacity(toolCalls.count)

        for (batchIndex, batch) in executionBatches(for: toolCalls).enumerated() {
            try Task.checkCancellation()
            await log.debug("AI executeBatch start: index=\(batchIndex) strategy=\(batch.strategyLabel) tools=\(batch.toolNamesForLogging)")
            switch batch.strategy {
            case .serial:
                for call in batch.toolCalls {
                    try Task.checkCancellation()
                    let execution = await execute(call)
                    try Task.checkCancellation()
                    orderedResults.append(execution)
                    if let onProgress {
                        await onProgress(execution)
                    }
                }
            case .concurrentReadOnly:
                var batchResults = Array<AIToolExecutionResult?>(repeating: nil, count: batch.toolCalls.count)
                try await withThrowingTaskGroup(of: (Int, AIToolExecutionResult).self) { group in
                    for (index, call) in batch.toolCalls.enumerated() {
                        try Task.checkCancellation()
                        group.addTask { [self] in
                            try Task.checkCancellation()
                            let execution = await execute(call)
                            try Task.checkCancellation()
                            return (index, execution)
                        }
                    }

                    for try await (index, execution) in group {
                        batchResults[index] = execution
                    }
                }
                try Task.checkCancellation()
                let orderedBatchResults = batchResults.compactMap { $0 }
                orderedResults.append(contentsOf: orderedBatchResults)
                if let onProgress {
                    for execution in orderedBatchResults {
                        try Task.checkCancellation()
                        await onProgress(execution)
                    }
                }
            }
            await log.debug("AI executeBatch end: index=\(batchIndex) strategy=\(batch.strategyLabel) tools=\(batch.toolNamesForLogging)")
        }

        try Task.checkCancellation()
        return orderedResults
    }

    private func executionBatches(for toolCalls: [AIToolCall]) -> [AIToolExecutionBatch] {
        var batches: [AIToolExecutionBatch] = []
        batches.reserveCapacity(toolCalls.count)

        for toolCall in toolCalls {
            let strategy = executionStrategy(for: toolCall)
            if strategy == .concurrentReadOnly,
               let lastIndex = batches.indices.last,
               batches[lastIndex].strategy == .concurrentReadOnly {
                batches[lastIndex].toolCalls.append(toolCall)
            } else {
                batches.append(
                    AIToolExecutionBatch(
                        strategy: strategy,
                        toolCalls: [toolCall]
                    )
                )
            }
        }

        return batches
    }

    private func executionStrategy(for toolCall: AIToolCall) -> AIToolExecutionStrategy {
        switch toolCall.tool {
        case "search_clipboard",
             "read_clipboard",
             "clipboard_stats",
             "list_tags",
             "transform_text",
             "list_templates",
             "list_smart_rules",
             "read_smart_rule",
             "list_script_plugins",
             "read_script_plugin",
             "read_skill_detail",
             "read_session_context",
             "web_search",
             "web_fetch":
            return .concurrentReadOnly
        default:
            return .serial
        }
    }

    private func executeReadSkillDetail(_ call: AIToolCall) async -> AIToolExecutionResult {
        let skillID = call.parameters["skill_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !skillID.isEmpty else {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("skill_id cannot be empty", comment: "AI tool read skill error: skill id empty"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("Skill read failed: skill_id cannot be empty.", comment: "AI tool read skill failure summary"))
        }

        guard let detail = skillRuntimeService.readSkillDetail(skillID: skillID) else {
            let availableIDs = skillRuntimeService.listSkillCatalog().map { AIJSONValue.string($0.id) }
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("Skill not found", comment: "AI tool read skill error: skill not found")),
                "available_skill_ids": .array(availableIDs)
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("Skill read failed: skill not found.", comment: "AI tool read skill missing summary"))
        }

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(true),
            "skill_id": .string(detail.skill.id),
            "name": .string(detail.skill.name),
            "description": .string(detail.skill.description),
            "detail_path": .string(detail.skill.detailPath),
            "risk_level": .string(detail.skill.riskLevel),
            "version": .string(detail.skill.version),
            "truncated": .bool(detail.truncated),
            "content": .string(detail.content)
        ])

        return AIToolExecutionResult(
            toolCall: updated,
            outputText: String(format: NSLocalizedString("Skill detail loaded: %@", comment: "AI tool read skill success summary"), detail.skill.id)
        )
    }

    var currentExecutionContext: AIToolExecutionContext? {
        AIToolExecutionContextScope.current
    }

    var sourceScope: AIToolScopedSource? {
        currentExecutionContext?.scopedSource
    }

    var isSmartRuleMode: Bool {
        currentExecutionContext?.mode == .smartRule
    }

    func smartRuleBlockedResult(
        for call: AIToolCall,
        error: String,
        outputText: String
    ) -> AIToolExecutionResult {
        var updated = call
        updated.approved = false
        updated.result = .object([
            "ok": .bool(false),
            "error": .string(error)
        ])
        return AIToolExecutionResult(toolCall: updated, outputText: outputText)
    }
}
