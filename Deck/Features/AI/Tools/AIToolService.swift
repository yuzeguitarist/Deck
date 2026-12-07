// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Execute AI tool calls (search / write / delete)

import Foundation
import AppKit

struct AIToolExecutionResult: Sendable {
    var toolCall: AIToolCall
    var outputText: String

    /// What a model reads back: the structured result as JSON when there is one, else the text.
    nonisolated var modelText: String {
        guard let result = toolCall.result else { return outputText }
        switch result {
        case .string(let value):
            return value
        case .number(let value):
            return value.rounded() == value && abs(value) < 1e15 ? String(Int(value)) : String(value)
        case .bool(let value):
            return value ? "true" : "false"
        case .null:
            return "null"
        case .object, .array:
            let object = result.foundationObject
            guard JSONSerialization.isValidJSONObject(object),
                  let data = try? JSONSerialization.data(withJSONObject: object),
                  let text = String(data: data, encoding: .utf8) else { return outputText }
            return text
        }
    }

    /// Whether the call was refused or reported failure.
    nonisolated var failed: Bool {
        toolCall.approved == false || toolCall.result?.objectValue?["ok"] == .bool(false)
    }
}

enum AISearchToolMode: String, Equatable {
    case auto
    case exact
    case fuzzy
    case regex
    case mixed
    case semantic

    var searchMode: SearchMode? {
        switch self {
        case .auto:
            return nil
        case .exact:
            return .exact
        case .fuzzy:
            return .fuzzy
        case .regex:
            return .regex
        case .mixed:
            return .mixed
        case .semantic:
            return .semantic
        }
    }

    var usesAutoFallback: Bool {
        self == .auto
    }
}

struct ParsedAISearchRequest: Equatable {
    let keyword: String
    let mode: AISearchToolMode
    let limit: Int
    let typeFilter: [String]?
    let tagId: Int
    let ruleFilters: SearchRuleFilters
}

enum AISearchRequestParseError: LocalizedError, Equatable {
    case emptyQueryAndRules
    case invalidMode(String)
    case invalidTagId

    var errorDescription: String? {
        switch self {
        case .emptyQueryAndRules:
            return NSLocalizedString("query 与规则不能同时为空", comment: "AI tool search parse error: query and rules both empty")
        case .invalidMode(let mode):
            return String(format: NSLocalizedString("mode 无效：%@", comment: "AI tool search parse error: invalid mode"), mode)
        case .invalidTagId:
            return NSLocalizedString("tag_id 无效", comment: "AI tool search parse error: invalid tag id")
        }
    }
}

struct AIToolScopedSource: Sendable {
    let itemID: Int64
    let uniqueID: String
    let type: String
    let appName: String
    let content: String
    let timestamp: Int64
}

struct AIToolExecutionContext: Sendable {
    enum Mode: Sendable {
        case chat
        case smartRule
    }

    let mode: Mode
    let autoApprove: Bool
    let scopedSource: AIToolScopedSource?
    let conversationID: UUID?
    let memoryTurnID: UUID?
    let approvalHandler: (@Sendable (AIToolCall) async -> Bool)?

    static let chat = chatContext()

    static func chatContext(
        conversationID: UUID? = nil,
        memoryTurnID: UUID? = nil,
        approvalHandler: (@Sendable (AIToolCall) async -> Bool)? = nil
    ) -> AIToolExecutionContext {
        AIToolExecutionContext(
            mode: .chat,
            autoApprove: false,
            scopedSource: nil,
            conversationID: conversationID,
            memoryTurnID: memoryTurnID,
            approvalHandler: approvalHandler
        )
    }

    static func smartRule(source: AIToolScopedSource) -> AIToolExecutionContext {
        AIToolExecutionContext(
            mode: .smartRule,
            autoApprove: true,
            scopedSource: source,
            conversationID: nil,
            memoryTurnID: nil,
            approvalHandler: nil
        )
    }
}

private enum AIToolExecutionContextScope {
    @TaskLocal static var current: AIToolExecutionContext?
}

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

private enum AISmartRuleToolParseError: LocalizedError {
    case invalidConditionLogic(String)
    case invalidConditionsFormat
    case invalidActionsFormat
    case invalidConditionObject(Int)
    case invalidActionObject(Int)

    var errorDescription: String? {
        switch self {
        case .invalidConditionLogic(let value):
            return String(format: NSLocalizedString("condition_logic 无效：%@", comment: "AI smart rule parse error: invalid condition logic"), value)
        case .invalidConditionsFormat:
            return NSLocalizedString("conditions 必须是对象数组", comment: "AI smart rule parse error: invalid conditions format")
        case .invalidActionsFormat:
            return NSLocalizedString("actions 必须是对象数组", comment: "AI smart rule parse error: invalid actions format")
        case .invalidConditionObject(let index):
            return String(format: NSLocalizedString("第 %d 个条件对象无效", comment: "AI smart rule parse error: invalid condition object"), index + 1)
        case .invalidActionObject(let index):
            return String(format: NSLocalizedString("第 %d 个动作对象无效", comment: "AI smart rule parse error: invalid action object"), index + 1)
        }
    }
}

private enum AISmartRuleMutationError: LocalizedError {
    case invalidRuleID
    case ruleNotFound(String)
    case missingUpdatePayload
    case invalidRuleFormat

    var errorDescription: String? {
        switch self {
        case .invalidRuleID:
            return NSLocalizedString("rule_id 缺失或无效", comment: "AI smart rule error: invalid rule id")
        case .ruleNotFound(let ruleID):
            return String(format: NSLocalizedString("智能规则不存在：%@", comment: "AI smart rule error: rule not found"), ruleID)
        case .missingUpdatePayload:
            return NSLocalizedString("缺少可修改内容：请提供 new_rule，或至少一个可更新字段", comment: "AI smart rule error: missing update payload")
        case .invalidRuleFormat:
            return NSLocalizedString("new_rule 必须是对象或 JSON 对象字符串", comment: "AI smart rule error: invalid new rule format")
        }
    }
}

final class AIToolService: @unchecked Sendable {
    static let shared = AIToolService()
    private let pluginGeneratorService = AIPluginGeneratorService.shared
    private let smartRuleService = SmartRuleService.shared
    private let skillRuntimeService = AISkillRuntimeService.shared
    private let memoryService = AIMemoryService.shared
    private let contextNoteService = AIContextNoteService.shared
    private let webToolService = WebToolService.shared
    private let maxToolSnippetCharacters = 2500
    private let maxWebContentCharacters = 30000

    #if DEBUG
    // Existing XCTest fixtures can inject approval when calling execute directly.
    @MainActor var approvalHandler: (@Sendable (AIToolCall) async -> Bool)?
    #endif

    private init() {}

    func defaultToolDefinitions() -> [AIToolDefinition] {
        [
            AIToolDefinition(
                name: "search_clipboard",
                description: "Search Deck clipboard history. Supports auto/exact/fuzzy/regex/mixed/semantic modes, slash-rule queries, and structured filters.",
                parameters: [
                    "query": .init(type: "string", description: "Optional search keywords (may mix /app:, /type:, and other slash rules)"),
                    "mode": .init(type: "string", description: "Search mode", enumValues: ["auto", "exact", "fuzzy", "regex", "mixed", "semantic"], defaultValue: .string("auto")),
                    "limit": .init(type: "integer", description: "Max items to return (default 10, max 50)", defaultValue: .number(10)),
                    "type_filter": .init(
                        type: "array",
                        description: "Optional type filter (text/richText/code/url/file/image/color)",
                        items: .init(type: "string", enumValues: ["text", "richText", "code", "url", "file", "image", "color"])
                    ),
                    "tag_id": .init(type: "integer", description: "Optional tag ID"),
                    "rule_query": .init(type: "string", description: "Optional slash-rule string (e.g. /app:wechat /type:text /type:lan)"),
                    "rule_filters": .init(type: "object", description: "Optional structured rules (app/date/type/lang/len and exclude variants)")
                ],
                required: []
            ),
            AIToolDefinition(
                name: "write_clipboard",
                description: "Append a new text entry to Deck clipboard history. Requires user approval.",
                parameters: [
                    "text": .init(type: "string", description: "Text content to write")
                ],
                required: ["text"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "delete_clipboard",
                description: "Delete a text/link/code/color clipboard record. Requires user approval.",
                parameters: [
                    "item_id": .init(type: "integer", description: "ID of the record to delete")
                ],
                required: ["item_id"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "list_script_plugins",
                description: "List installed script plugins (manifest metadata only). Optional keyword search over plugin_id, plugin_name, and description.",
                parameters: [
                    "query": .init(type: "string", description: "Optional keyword (matches plugin_id / plugin_name / description)"),
                    "limit": .init(type: "integer", description: "Max items to return (optional, default 30, max 100)", defaultValue: .number(30))
                ],
                required: []
            ),
            AIToolDefinition(
                name: "read_script_plugin",
                description: "Load full plugin content by plugin_id (manifest + primary files) for incremental edits.",
                parameters: [
                    "plugin_id": .init(type: "string", description: "Target plugin ID (directory name)")
                ],
                required: ["plugin_id"]
            ),
            AIToolDefinition(
                name: "read_skill_detail",
                description: "Read one skill detail (SKILL.md) by skill_id on demand.",
                parameters: [
                    "skill_id": .init(type: "string", description: "Target skill ID from skills-index.json")
                ],
                required: ["skill_id"]
            ),
            AIToolDefinition(
                name: "record_memory",
                description: "Persist one long-term user memory for future turns. Constraints: <=30 chars, max one write per user turn.",
                parameters: [
                    "memory": .init(type: "string", description: "Memory text to persist. Must be short and reusable."),
                    "ttl_seconds": .init(type: "integer", description: "Expiry in seconds, selected by the AI based on expected relevance window.")
                ],
                required: ["memory"]
            ),
            AIToolDefinition(
                name: "delete_memory",
                description: "Delete saved long-term memories. No user approval required. Supports batch delete with no count limit.",
                parameters: [
                    "memory_id": .init(type: "string", description: "Single memory UUID to delete (optional)."),
                    "memory_ids": .init(type: "array", description: "Multiple memory UUIDs to delete (optional, unlimited).", items: .init(type: "string")),
                    "memory": .init(type: "string", description: "Single memory text to delete by exact content match (optional)."),
                    "memories": .init(type: "array", description: "Multiple memory texts to delete by exact content match (optional, unlimited).", items: .init(type: "string"))
                ],
                required: []
            ),
            AIToolDefinition(
                name: "save_session_context",
                description: "Save one encrypted long-form session/project context note (Skills-style YAML header + plain body). One file per save. Title/source caps: if text contains CJK Han use character count; otherwise English word count (title ≤30, source ≤150). No user approval. Max one save per user turn.",
                parameters: [
                    "title": .init(type: "string", description: "Short title for index injection."),
                    "source": .init(type: "string", description: "Provenance or scope (e.g. client, migration name)."),
                    "body": .init(type: "string", description: "Long plain-text body (not injected each turn)."),
                    "ttl_seconds": .init(type: "integer", description: "Optional expiry; AI picks based on expected relevance window.")
                ],
                required: ["title", "source", "body"]
            ),
            AIToolDefinition(
                name: "read_session_context",
                description: "Load full body of one saved session context by context_id (from injected session_context_index). Read-only; no user approval.",
                parameters: [
                    "context_id": .init(type: "string", description: "UUID from session_context_index")
                ],
                required: ["context_id"]
            ),
            AIToolDefinition(
                name: "delete_session_context",
                description: "Delete one or more saved session context notes by context_id. No user approval.",
                parameters: [
                    "context_id": .init(type: "string", description: "Single context UUID to delete (optional)."),
                    "context_ids": .init(type: "array", description: "Multiple context UUIDs (optional).", items: .init(type: "string"))
                ],
                required: []
            ),
            AIToolDefinition(
                name: "run_script_transform",
                description: "Run a script plugin to transform text. If the plugin declares network access and is not authorized, the user is prompted first; otherwise it runs immediately.",
                parameters: [
                    "plugin_id": .init(type: "string", description: "Target plugin ID (directory name)"),
                    "input": .init(type: "string", description: "Input text passed to transform(input)")
                ],
                required: ["plugin_id", "input"]
            ),
            AIToolDefinition(
                name: "generate_script_plugin",
                description: "Create a JavaScript script plugin from model output and save it under Deck's scripts directory. Native JSON/JavaScript preflight runs automatically before approval. Requires user approval.",
                parameters: [
                    "plugin_id": .init(type: "string", description: "Plugin directory ID (optional; auto-generated if omitted)"),
                    "plugin_name": .init(type: "string", description: "Display name (optional)"),
                    "manifest_json": .init(type: "string", description: "Full manifest.json content"),
                    "script_code": .init(type: "string", description: "Main script; must define transform(input)"),
                    "requires_network": .init(type: "boolean", description: "Declare network permission (optional, default false)", defaultValue: .bool(false)),
                    "overwrite": .init(type: "boolean", description: "Overwrite if the plugin already exists (optional, default false)", defaultValue: .bool(false))
                ],
                required: ["manifest_json", "script_code"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "modify_script_plugin",
                description: "Apply an apply_patch-style diff to an existing JavaScript plugin. The patch is preflighted in a temporary copy before approval. Requires user approval.",
                parameters: [
                    "plugin_id": .init(type: "string", description: "Target plugin ID (directory name)"),
                    "patch": .init(type: "string", description: "apply_patch-style patch; must include Begin/End Patch markers")
                ],
                required: ["plugin_id", "patch"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "delete_script_plugin",
                description: "Delete an existing JavaScript plugin directory by plugin_id. Requires user approval.",
                parameters: [
                    "plugin_id": .init(type: "string", description: "Target plugin ID (directory name)")
                ],
                required: ["plugin_id"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "generate_smart_rule",
                description: "Create a new Deck Smart Rule from structured conditions and actions. The rule is validated and shown in a rich approval UI before saving. Requires user approval.",
                parameters: [
                    "rule_name": .init(type: "string", description: "Human-readable rule name"),
                    "is_enabled": .init(type: "boolean", description: "Whether the rule should be enabled immediately (optional, default true)", defaultValue: .bool(true)),
                    "condition_logic": .init(type: "string", description: "How to combine conditions", enumValues: ["all", "any"], defaultValue: .string("all")),
                    "conditions": .init(
                        type: "array",
                        description: "Array of condition objects. Supported types: content_contains{text}, content_matches{text}, content_type{content_type}, source_app{text}, content_length{compare_op,length}, has_custom_title{}.",
                        items: .init(type: "object")
                    ),
                    "actions": .init(
                        type: "array",
                        description: "Array of action objects. Supported types: add_tag{value}, mark_sensitive{}, auto_delete{minutes}, transform{transform}, script_plugin{plugin_id}, ai_prompt{prompt}, ignore{}.",
                        items: .init(type: "object")
                    )
                ],
                required: ["rule_name", "conditions", "actions"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "list_smart_rules",
                description: "List saved Deck Smart Rules by metadata only. Optional keyword search over rule names.",
                parameters: [
                    "query": .init(type: "string", description: "Optional keyword filter over rule_name"),
                    "limit": .init(type: "integer", description: "Max items to return (optional, default 30, max 100)", defaultValue: .number(30))
                ],
                required: []
            ),
            AIToolDefinition(
                name: "read_smart_rule",
                description: "Read one saved Deck Smart Rule with full conditions and actions by rule_id.",
                parameters: [
                    "rule_id": .init(type: "string", description: "Target Smart Rule UUID")
                ],
                required: ["rule_id"]
            ),
            AIToolDefinition(
                name: "modify_smart_rule",
                description: "Modify an existing Deck Smart Rule. Supports full replacement via new_rule or partial field updates. The updated rule is validated and shown in approval UI before saving. Requires user approval.",
                parameters: [
                    "rule_id": .init(type: "string", description: "Target Smart Rule UUID"),
                    "new_rule": .init(type: "object", description: "Optional full replacement object. Uses the same fields as generate_smart_rule: rule_name, is_enabled, condition_logic, conditions, actions."),
                    "rule_name": .init(type: "string", description: "Optional new rule name"),
                    "is_enabled": .init(type: "boolean", description: "Optional enabled state"),
                    "condition_logic": .init(type: "string", description: "Optional condition combination mode", enumValues: ["all", "any"]),
                    "conditions": .init(
                        type: "array",
                        description: "Optional full replacement for conditions. Supported types: content_contains{text}, content_matches{text}, content_type{content_type}, source_app{text}, content_length{compare_op,length}, has_custom_title{}.",
                        items: .init(type: "object")
                    ),
                    "actions": .init(
                        type: "array",
                        description: "Optional full replacement for actions. Supported types: add_tag{value}, mark_sensitive{}, auto_delete{minutes}, transform{transform}, script_plugin{plugin_id}, ai_prompt{prompt}, ignore{}.",
                        items: .init(type: "object")
                    )
                ],
                required: ["rule_id"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "delete_smart_rule",
                description: "Delete an existing Deck Smart Rule by rule_id. Requires user approval.",
                parameters: [
                    "rule_id": .init(type: "string", description: "Target Smart Rule UUID")
                ],
                required: ["rule_id"],
                needsApproval: true
            ),
            AIToolDefinition(
                name: "web_search",
                description: "Search the web for real-time information. Returns summarized results from relevant web pages. Use when you need up-to-date information beyond your knowledge cutoff, or need to verify current facts. No user approval required.",
                parameters: [
                    "query": .init(type: "string", description: "The search query. Be specific and include relevant keywords. For recent events, include the current year."),
                    "num_results": .init(type: "integer", description: "Number of results to return (default 8, max 20)", defaultValue: .number(8))
                ],
                required: ["query"]
            ),
            AIToolDefinition(
                name: "web_fetch",
                description: "Fetch content from a URL and return it as readable markdown or plain text. Use when you need to read a specific web page. No user approval required.",
                parameters: [
                    "url": .init(type: "string", description: "The fully-formed URL to fetch (must start with http:// or https://)"),
                    "format": .init(type: "string", description: "Output format", enumValues: ["markdown", "text"], defaultValue: .string("markdown"))
                ],
                required: ["url"]
            )
        ]
    }

    func smartRuleToolDefinitions() -> [AIToolDefinition] {
        let allowed: Set<String> = [
            "search_clipboard",
            "write_clipboard",
            "delete_clipboard",
            "list_script_plugins",
            "read_script_plugin",
            "read_skill_detail",
            "run_script_transform",
            "web_search",
            "web_fetch"
        ]
        return defaultToolDefinitions().filter { allowed.contains($0.name) }
    }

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

    static func parseSearchRequestParameters(_ parameters: [String: AIJSONValue]) throws -> ParsedAISearchRequest {
        let rawMode = parameters["mode"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? "auto"
        guard let mode = AISearchToolMode(rawValue: rawMode) else {
            throw AISearchRequestParseError.invalidMode(rawMode)
        }

        let limit = max(1, min(50, parameters["limit"]?.intValue ?? 10))

        let rawQuery = parameters["query"]?.stringValue ?? ""
        let parsedQuery = SearchRuleParser.parseForAISearchText(rawQuery)
        var keyword = parsedQuery.keyword
        var mergedFilters = parsedQuery.ruleFilters

        if let ruleQuery = parameters["rule_query"]?.stringValue,
           !ruleQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let parsedRuleQuery = SearchRuleParser.parseForAISearchText(ruleQuery)
            if !parsedRuleQuery.keyword.isEmpty {
                if keyword.isEmpty {
                    keyword = parsedRuleQuery.keyword
                } else {
                    keyword = (keyword + " " + parsedRuleQuery.keyword)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            mergedFilters.merge(with: parsedRuleQuery.ruleFilters)
        }

        if let structured = parameters["rule_filters"]?.objectValue {
            let parsedStructured = parseStructuredRuleFilters(structured)
            mergedFilters.merge(with: parsedStructured)
        }

        let typeFilter: [String]?
        if let value = parameters["type_filter"] {
            let allowed = Set(["text", "richText", "code", "url", "file", "image", "color"])
            let values = parseStringArray(value)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { allowed.contains($0) }
            typeFilter = values.isEmpty ? nil : values
        } else {
            typeFilter = nil
        }

        let tagId: Int
        if parameters["tag_id"] != nil {
            guard let parsedTagId = parameters["tag_id"]?.intValue else {
                throw AISearchRequestParseError.invalidTagId
            }
            tagId = parsedTagId
        } else {
            tagId = -1
        }

        guard !keyword.isEmpty || !mergedFilters.isEmpty else {
            throw AISearchRequestParseError.emptyQueryAndRules
        }

        return ParsedAISearchRequest(
            keyword: keyword,
            mode: mode,
            limit: limit,
            typeFilter: typeFilter,
            tagId: tagId,
            ruleFilters: mergedFilters
        )
    }

    func execute(_ toolCall: AIToolCall) async -> AIToolExecutionResult {
        switch toolCall.tool {
        case "search_clipboard":
            return await executeSearch(toolCall)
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
            var updated = toolCall
            updated.result = .object([
                "ok": .bool(false),
                "error": .string("未知工具：\(toolCall.tool)")
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("工具调用失败：未知工具 %@", comment: "AI tool execution error: unknown tool"), toolCall.tool)
            )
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

    private func executeSearch(_ call: AIToolCall) async -> AIToolExecutionResult {
        if let scoped = sourceScope {
            return executeScopedSearch(call, scoped: scoped)
        }

        let request: ParsedAISearchRequest
        do {
            request = try Self.parseSearchRequestParameters(call.parameters)
        } catch {
            var updated = call
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(error.localizedDescription)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("搜索失败：%@", comment: "AI tool search failed with localized error"), error.localizedDescription)
            )
        }

        guard let searchResult = await DeckDataStore.shared.searchItemsForAI(
            keyword: request.keyword,
            typeFilter: request.typeFilter,
            tagId: request.tagId,
            ruleFilters: request.ruleFilters,
            preferredMode: request.mode.searchMode,
            useAutoMode: request.mode.usesAutoFallback,
            limit: request.limit
        ) else {
            var updated = call
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("搜索执行失败（可能是正则表达式无效）", comment: "AI tool search execution failed"))
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: NSLocalizedString("搜索失败：搜索执行失败（可能是正则表达式无效）", comment: "AI tool search failure summary")
            )
        }

        let filtered = searchResult.items.filter { item in
            !item.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !looksLikeSearchRuleItem(item.searchText)
        }
        let selected = Array(filtered.prefix(request.limit))

        let resultRows: [AIJSONValue] = selected.map { item in
            .object([
                "item_id": .number(Double(item.id ?? -1)),
                "unique_id": .string(item.uniqueId),
                "type": .string(item.itemType.rawValue),
                "snippet": .string(makeToolSnippet(from: item.searchText)),
                "app_name": .string(item.appName),
                "timestamp": .number(Double(item.timestamp)),
                "tag_id": .number(Double(item.tagId))
            ])
        }

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(true),
            "count": .number(Double(selected.count)),
            "used_mode": .string(searchResult.usedMode.rawValue),
            "items": .array(resultRows)
        ])

        return AIToolExecutionResult(
            toolCall: updated,
            outputText: selected.isEmpty
                ? NSLocalizedString("未搜索到相关剪贴板记录。", comment: "AI tool search: no clipboard records found")
                : String(format: NSLocalizedString("搜索完成，共找到 %d 条记录。", comment: "AI tool search: found record count"), selected.count)
        )
    }

    private func executeScopedSearch(_ call: AIToolCall, scoped: AIToolScopedSource) -> AIToolExecutionResult {
        let query = call.parameters["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let mode = call.parameters["mode"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "scoped"

        let shouldInclude: Bool = {
            guard !query.isEmpty else { return true }
            let token = query.lowercased()
            return scoped.content.lowercased().contains(token)
                || scoped.appName.lowercased().contains(token)
                || scoped.type.lowercased().contains(token)
                || String(scoped.itemID).contains(token)
        }()

        let rows: [AIJSONValue] = shouldInclude
            ? [
                .object([
                    "item_id": .number(Double(scoped.itemID)),
                    "unique_id": .string(scoped.uniqueID),
                    "type": .string(scoped.type),
                    "snippet": .string(makeToolSnippet(from: scoped.content)),
                    "app_name": .string(scoped.appName),
                    "timestamp": .number(Double(scoped.timestamp)),
                    "tag_id": .number(-1)
                ])
            ]
            : []

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(true),
            "count": .number(Double(rows.count)),
            "used_mode": .string(mode.isEmpty ? "scoped" : mode),
            "items": .array(rows)
        ])

        return AIToolExecutionResult(
            toolCall: updated,
            outputText: rows.isEmpty
                ? NSLocalizedString("当前 Smart Rule 作用域内未命中记录。", comment: "AI tool search: no scoped Smart Rule match")
                : NSLocalizedString("Smart Rule 作用域搜索完成。", comment: "AI tool search: Smart Rule scoped search complete")
        )
    }

    private static func parseStructuredRuleFilters(_ raw: [String: AIJSONValue]) -> SearchRuleFilters {
        var filters = SearchRuleFilters()
        let normalized = Dictionary(uniqueKeysWithValues: raw.map { ($0.key.lowercased(), $0.value) })

        func value(for keys: [String]) -> AIJSONValue? {
            for key in keys {
                if let value = normalized[key.lowercased()] {
                    return value
                }
            }
            return nil
        }

        func merge(kind: SearchRuleKind, keys: [String], useSizeParser: Bool = false) {
            guard let rawValue = value(for: keys) else { return }
            let parsedValues = useSizeParser
                ? Self.parseSizeExpressions(rawValue)
                : Self.parseStringArray(rawValue)
            let values = parsedValues
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !values.isEmpty else { return }
            if useSizeParser {
                for value in values {
                    filters.merge(with: SearchRuleParser.filters(for: kind, value: value))
                }
            } else {
                let joined = values.joined(separator: "+")
                filters.merge(with: SearchRuleParser.filters(for: kind, value: joined))
            }
        }

        merge(kind: .app, keys: ["app", "apps", "app_names", "include_apps", "include_app_names"])
        merge(kind: .appExclude, keys: ["app_exclude", "apps_exclude", "app_names_exclude", "exclude_apps", "exclude_app_names"])
        merge(kind: .date, keys: ["date", "dates", "date_intervals", "include_dates"])
        merge(kind: .dateExclude, keys: ["date_exclude", "dates_exclude", "date_intervals_exclude", "exclude_dates"])
        merge(kind: .type, keys: ["type", "types", "include_types"])
        merge(kind: .typeExclude, keys: ["type_exclude", "types_exclude", "exclude_types"])
        merge(kind: .lang, keys: ["lang", "language", "languages", "include_languages", "include_langs"])
        merge(kind: .langExclude, keys: ["lang_exclude", "language_exclude", "languages_exclude", "exclude_languages", "exclude_langs"])
        merge(kind: .size, keys: ["len", "size", "sizes", "include_sizes"], useSizeParser: true)
        merge(kind: .sizeExclude, keys: ["len_exclude", "size_exclude", "sizes_exclude", "exclude_sizes"], useSizeParser: true)

        return filters
    }

    private static func parseStringArray(_ value: AIJSONValue) -> [String] {
        switch value {
        case .string(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : [trimmed]
        case .number(let number):
            if !number.isFinite { return [] }
            return [String(Int(number.rounded()))]
        case .bool(let bool):
            return [bool ? "true" : "false"]
        case .array(let values):
            return values.flatMap { parseStringArray($0) }
        case .object(let object):
            if let raw = object["raw"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                return [raw]
            }
            return []
        case .null:
            return []
        }
    }

    private static func parseSizeExpressions(_ value: AIJSONValue) -> [String] {
        switch value {
        case .object(let object):
            if let raw = object["raw"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty {
                return [raw]
            }
            let op = object["op"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let numeric = object["value"]?.intValue else { return [] }
            let safeOp = [">", "<", "="].contains(op) ? op : "="
            return ["\(safeOp)\(numeric)"]
        case .array(let values):
            return values.flatMap { parseSizeExpressions($0) }
        default:
            return parseStringArray(value)
        }
    }

    private static func parseSmartRuleDraft(parameters: [String: AIJSONValue]) throws -> AISmartRuleDraft {
        let normalizedParameters = normalizeKeys(parameters)
        let ruleName = stringValue(in: normalizedParameters, keys: ["rule_name", "name"]) ?? ""
        let isEnabled = parseBool(normalizedParameters["is_enabled"] ?? normalizedParameters["enabled"]) ?? true

        let rawLogic = stringValue(in: normalizedParameters, keys: ["condition_logic", "logic"])?
            .lowercased() ?? "all"
        let conditionLogic: SmartRule.ConditionLogic
        switch rawLogic {
        case "all", "and":
            conditionLogic = .all
        case "any", "or":
            conditionLogic = .any
        default:
            throw AISmartRuleToolParseError.invalidConditionLogic(rawLogic)
        }

        let conditionObjects = try parseObjectArray(
            normalizedParameters["conditions"],
            invalidFormatError: .invalidConditionsFormat,
            invalidObjectError: { .invalidConditionObject($0) }
        )
        let actionObjects = try parseObjectArray(
            normalizedParameters["actions"],
            invalidFormatError: .invalidActionsFormat,
            invalidObjectError: { .invalidActionObject($0) }
        )

        let conditions = conditionObjects.map { parseSmartRuleConditionDraft(from: $0) }
        let actions = actionObjects.map { parseSmartRuleActionDraft(from: $0) }

        return AISmartRuleDraft(
            ruleName: ruleName,
            isEnabled: isEnabled,
            conditionLogic: conditionLogic,
            conditions: conditions,
            actions: actions
        )
    }

    private static func parseSmartRuleConditionDraft(from rawObject: [String: AIJSONValue]) -> AISmartRuleDraft.ConditionDraft {
        let object = normalizeKeys(rawObject)
        let type = canonicalConditionType(from: stringValue(in: object, keys: ["type"]) ?? "")
        let text = stringValue(in: object, keys: ["text", "value", "pattern", "query", "app"])
        let contentType = stringValue(in: object, keys: ["content_type", "item_type", "value"])
        let compareOp = parseCompareOp(stringValue(in: object, keys: ["compare_op", "op"]))
        let length = intValue(in: object, keys: ["length", "value", "size"])

        return AISmartRuleDraft.ConditionDraft(
            type: type,
            text: text,
            contentType: contentType,
            compareOp: compareOp,
            length: length
        )
    }

    private static func parseSmartRuleActionDraft(from rawObject: [String: AIJSONValue]) -> AISmartRuleDraft.ActionDraft {
        let object = normalizeKeys(rawObject)
        let type = canonicalActionType(from: stringValue(in: object, keys: ["type"]) ?? "")
        let value = stringValue(in: object, keys: ["value", "tag", "tag_name", "name"])
        let minutes = intValue(in: object, keys: ["minutes", "value"])
        let transform = stringValue(in: object, keys: ["transform", "transform_code", "value"])
        let pluginId = stringValue(in: object, keys: ["plugin_id", "value", "script_plugin_id"])
        let prompt = stringValue(in: object, keys: ["prompt", "text", "value"])

        return AISmartRuleDraft.ActionDraft(
            type: type,
            value: value,
            minutes: minutes,
            transform: transform,
            pluginId: pluginId,
            prompt: prompt
        )
    }

    private static func parseObjectArray(
        _ value: AIJSONValue?,
        invalidFormatError: AISmartRuleToolParseError,
        invalidObjectError: (Int) -> AISmartRuleToolParseError
    ) throws -> [[String: AIJSONValue]] {
        guard let value else { return [] }

        switch value {
        case .object(let object):
            return [object]
        case .array(let values):
            return try values.enumerated().map { index, element in
                guard let object = decodeObjectValue(element) else {
                    throw invalidObjectError(index)
                }
                return object
            }
        case .string(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let decoded = decodeJSONString(trimmed) else {
                throw invalidFormatError
            }
            return try parseObjectArray(
                decoded,
                invalidFormatError: invalidFormatError,
                invalidObjectError: invalidObjectError
            )
        default:
            throw invalidFormatError
        }
    }

    private static func parseSmartRuleRuleObject(_ value: AIJSONValue?) throws -> [String: AIJSONValue]? {
        guard let value else { return nil }

        switch value {
        case .object(let object):
            return object
        case .string(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let decoded = decodeJSONString(trimmed),
                  case .object(let object) = decoded else {
                throw AISmartRuleMutationError.invalidRuleFormat
            }
            return object
        default:
            throw AISmartRuleMutationError.invalidRuleFormat
        }
    }

    private static func parseSmartRuleID(from parameters: [String: AIJSONValue]) throws -> UUID {
        let normalizedParameters = normalizeKeys(parameters)
        let rawRuleID = stringValue(in: normalizedParameters, keys: ["rule_id", "id"]) ?? ""
        guard let ruleID = UUID(uuidString: rawRuleID) else {
            throw AISmartRuleMutationError.invalidRuleID
        }
        return ruleID
    }

    private static func decodeObjectValue(_ value: AIJSONValue) -> [String: AIJSONValue]? {
        switch value {
        case .object(let object):
            return object
        case .string(let raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let decoded = decodeJSONString(trimmed),
                  case .object(let object) = decoded else {
                return nil
            }
            return object
        default:
            return nil
        }
    }

    private static func decodeJSONString(_ raw: String) -> AIJSONValue? {
        guard let data = raw.data(using: .utf8),
              let jsonObject = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        return AIJSONValue.from(any: jsonObject)
    }

    private static func parseBool(_ value: AIJSONValue?) -> Bool? {
        guard let value else { return nil }
        switch value {
        case .bool(let bool):
            return bool
        case .number(let number):
            return number != 0
        case .string(let text):
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes", "on":
                return true
            case "false", "0", "no", "off":
                return false
            default:
                return nil
            }
        default:
            return nil
        }
    }

    private static func normalizeKeys(_ object: [String: AIJSONValue]) -> [String: AIJSONValue] {
        Dictionary(uniqueKeysWithValues: object.map { ($0.key.lowercased(), $0.value) })
    }

    private static func stringValue(in object: [String: AIJSONValue], keys: [String]) -> String? {
        for key in keys {
            guard let value = object[key.lowercased()] else { continue }
            switch value {
            case .string(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            case .number(let number):
                if number.isFinite { return String(Int(number.rounded())) }
            default:
                continue
            }
        }
        return nil
    }

    private static func intValue(in object: [String: AIJSONValue], keys: [String]) -> Int? {
        for key in keys {
            if let value = object[key.lowercased()]?.intValue {
                return value
            }
        }
        return nil
    }

    private static func parseCompareOp(_ raw: String?) -> RuleCondition.CompareOp? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return nil
        }

        switch raw {
        case ">", "gt", "greater_than", "greaterthan":
            return .greaterThan
        case "<", "lt", "less_than", "lessthan":
            return .lessThan
        case "=", "eq", "equals":
            return .equals
        default:
            return nil
        }
    }

    private static func canonicalConditionType(from raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "content_contains", "contains":
            return "content_contains"
        case "content_matches", "matches", "regex":
            return "content_matches"
        case "content_type", "type", "type_is":
            return "content_type"
        case "source_app", "app", "source":
            return "source_app"
        case "content_length", "length", "size":
            return "content_length"
        case "has_custom_title", "custom_title", "titled":
            return "has_custom_title"
        default:
            return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    private static func canonicalActionType(from raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "add_tag", "tag":
            return "add_tag"
        case "mark_sensitive", "sensitive":
            return "mark_sensitive"
        case "auto_delete", "delete_after":
            return "auto_delete"
        case "transform", "builtin_transform":
            return "transform"
        case "script_plugin", "plugin":
            return "script_plugin"
        case "ai_prompt", "ai_automation", "automation":
            return "ai_prompt"
        case "ignore", "do_not_save":
            return "ignore"
        default:
            return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    private func executeWrite(_ call: AIToolCall) async -> AIToolExecutionResult {
        let text = call.parameters["text"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else {
            var updated = call
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("text 不能为空", comment: "AI tool write error: text empty"))
            ])
            updated.approved = false
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("写入失败：text 不能为空", comment: "AI tool write failure summary"))
        }

        let approved = await requestApprovalIfNeeded(for: call)
        guard approved else {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("用户拒绝写入", comment: "AI tool write denied by user"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("已拒绝写入操作。", comment: "AI tool write denied summary"))
        }

        let savedItem = await withCheckedContinuation { (continuation: CheckedContinuation<ClipboardItem, Never>) in
            Task { @MainActor in
                let data = Data(text.utf8)
                let item = ClipboardItem(
                    pasteboardType: .string,
                    data: data,
                    previewData: nil,
                    timestamp: Int64(Date().timeIntervalSince1970),
                    appPath: "",
                    appName: "Deck AI",
                    searchText: text,
                    contentLength: text.count
                )
                DeckDataStore.shared.insertItem(
                    item,
                    completion: { inserted in
                        continuation.resume(returning: inserted)
                    },
                    shouldSyncToCloud: true
                )
            }
        }

        var updated = call
        updated.approved = true
        var resultObject: [String: AIJSONValue] = [
            "ok": .bool(true),
            "item_id": .number(Double(savedItem.id ?? -1)),
            "unique_id": .string(savedItem.uniqueId)
        ]
        if let scoped = sourceScope {
            resultObject["source_item_id"] = .number(Double(scoped.itemID))
        }
        updated.result = .object(resultObject)

        return AIToolExecutionResult(
            toolCall: updated,
            outputText: NSLocalizedString("已写入新的剪贴板记录。", comment: "AI tool write success summary")
        )
    }

    private func executeDelete(_ call: AIToolCall) async -> AIToolExecutionResult {
        guard let itemID = call.parameters["item_id"]?.intValue else {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("item_id 缺失或无效", comment: "AI tool delete error: item id missing or invalid"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("删除失败：item_id 无效", comment: "AI tool delete failure: invalid item id"))
        }

        if let scoped = sourceScope, Int64(itemID) != scoped.itemID {
            return smartRuleBlockedResult(
                for: call,
                error: NSLocalizedString("Smart Rule 仅允许操作触发当前规则的条目", comment: "AI tool Smart Rule restriction: only current item allowed"),
                outputText: NSLocalizedString("已拦截：Smart Rule 只能删除当前触发条目。", comment: "AI tool Smart Rule restriction summary for delete")
            )
        }

        let targets = await DeckDataStore.shared.fetchItems(ids: [Int64(itemID)])
        guard let target = targets.first else {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("记录不存在", comment: "AI tool delete error: record not found"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("删除失败：记录不存在", comment: "AI tool delete failure: record not found"))
        }

        let allowedTypes: Set<ClipItemType> = [.text, .url, .code, .color]
        guard allowedTypes.contains(target.itemType) else {
            var updated = call
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("该类型不允许删除", comment: "AI tool delete error: unsupported type"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("删除失败：仅支持删除文本/链接/代码/颜色记录", comment: "AI tool delete failure: unsupported type summary"))
        }

        var approvalCall = call
        let targetText = makeToolSnippet(from: target.searchText)
        approvalCall.parameters["item_text"] = .string(targetText)
        approvalCall.parameters["item_type"] = .string(target.itemType.rawValue)

        let approved = await requestApprovalIfNeeded(for: approvalCall)
        guard approved else {
            var updated = approvalCall
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("用户取消删除", comment: "AI tool delete cancelled by user"))
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: NSLocalizedString("已取消删除操作。", comment: "AI tool delete cancelled summary"))
        }

        await DeckDataStore.shared.deleteItemById(id: Int64(itemID))

        var updated = approvalCall
        updated.approved = true
        updated.result = .object([
            "ok": .bool(true),
            "deleted_item_id": .number(Double(itemID))
        ])

        return AIToolExecutionResult(
            toolCall: updated,
            outputText: NSLocalizedString("记录已删除。", comment: "AI tool delete success summary")
        )
    }

    private func executeListScriptPlugins(_ call: AIToolCall) async -> AIToolExecutionResult {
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

    private func executeReadScriptPlugin(_ call: AIToolCall) async -> AIToolExecutionResult {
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

    private func executeRecordMemory(_ call: AIToolCall) async -> AIToolExecutionResult {
        let memory = call.parameters["memory"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !memory.isEmpty else {
            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(false),
                "saved": .bool(false),
                "reason": .string("memory_empty")
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: NSLocalizedString("记忆写入失败：memory 不能为空。", comment: "AI tool record memory failure summary")
            )
        }

        let ttlSeconds = call.parameters["ttl_seconds"]?.intValue
        let context = currentExecutionContext
        let outcome = await memoryService.saveMemoryFromTool(
            content: memory,
            ttlSeconds: ttlSeconds,
            conversationID: context?.conversationID,
            turnID: context?.memoryTurnID
        )

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(outcome.ok),
            "saved": .bool(outcome.saved),
            "reason": .string(outcome.reason),
            "active_count": .number(Double(outcome.activeCount)),
            "memory": outcome.memory.map(AIJSONValue.string) ?? .null
        ])

        let outputText = outcome.saved
            ? "记忆已记录。"
            : "记忆未写入：\(outcome.reason)"
        return AIToolExecutionResult(toolCall: updated, outputText: outputText)
    }

    private func executeDeleteMemory(_ call: AIToolCall) async -> AIToolExecutionResult {
        var memoryIDs: [String] = []
        var contents: [String] = []

        if let singleID = call.parameters["memory_id"]?.stringValue {
            memoryIDs.append(singleID)
        }
        if let idArray = call.parameters["memory_ids"] {
            memoryIDs.append(contentsOf: Self.parseStringArray(idArray))
        }
        if let singleMemory = call.parameters["memory"]?.stringValue {
            contents.append(singleMemory)
        }
        if let contentArray = call.parameters["memories"] {
            contents.append(contentsOf: Self.parseStringArray(contentArray))
        }

        let outcome = await memoryService.deleteMemoriesFromTool(
            memoryIDs: memoryIDs,
            contents: contents
        )

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(outcome.ok),
            "deleted": .bool(outcome.deleted),
            "reason": .string(outcome.reason),
            "deleted_count": .number(Double(outcome.deletedCount)),
            "active_count": .number(Double(outcome.activeCount)),
            "deleted_memory_ids": .array(outcome.deletedMemoryIDs.map { .string($0) })
        ])

        let outputText = outcome.deleted
            ? "已删除 \(outcome.deletedCount) 条记忆。"
            : "未删除记忆：\(outcome.reason)"
        return AIToolExecutionResult(toolCall: updated, outputText: outputText)
    }

    private func executeSaveSessionContext(_ call: AIToolCall) async -> AIToolExecutionResult {
        let title = call.parameters["title"]?.stringValue ?? ""
        let source = call.parameters["source"]?.stringValue ?? ""
        let body = call.parameters["body"]?.stringValue ?? ""
        let ttlSeconds = call.parameters["ttl_seconds"]?.intValue
        let context = currentExecutionContext

        let outcome = await contextNoteService.saveFromTool(
            title: title,
            source: source,
            body: body,
            ttlSeconds: ttlSeconds,
            conversationID: context?.conversationID,
            turnID: context?.memoryTurnID
        )

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(outcome.ok),
            "saved": .bool(outcome.saved),
            "reason": .string(outcome.reason),
            "active_count": .number(Double(outcome.activeCount)),
            "context_id": outcome.contextId.map(AIJSONValue.string) ?? .null
        ])

        let outputText = outcome.saved
            ? NSLocalizedString("会话上下文已保存。", comment: "AI tool save session context success")
            : String(format: NSLocalizedString("会话上下文未保存：%@", comment: "AI tool save session context failure"), outcome.reason)
        return AIToolExecutionResult(toolCall: updated, outputText: outputText)
    }

    private func executeReadSessionContext(_ call: AIToolCall) async -> AIToolExecutionResult {
        let rawID = call.parameters["context_id"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let id = UUID(uuidString: rawID) else {
            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(false),
                "reason": .string("invalid_context_id")
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: NSLocalizedString("读取失败：context_id 无效。", comment: "AI tool read session context invalid id")
            )
        }

        let result = await contextNoteService.readFullNote(id: id)

        guard result.ok, let fullBody = result.body else {
            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(false),
                "reason": .string(result.reason),
                "context_id": result.contextId.map(AIJSONValue.string) ?? .null
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("读取失败：%@", comment: "AI tool read session context failure"), result.reason)
            )
        }

        var snippet = fullBody
        var truncated = false
        if snippet.count > maxToolSnippetCharacters {
            snippet = String(snippet.prefix(maxToolSnippetCharacters))
            truncated = true
        }

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(true),
            "reason": .string("ok"),
            "context_id": .string(id.uuidString),
            "title": result.title.map(AIJSONValue.string) ?? .null,
            "source": result.source.map(AIJSONValue.string) ?? .null,
            "truncated": .bool(truncated),
            "body": .string(snippet)
        ])

        let summary = truncated
            ? NSLocalizedString("已加载会话上下文（正文已截断）。", comment: "AI tool read session context truncated")
            : NSLocalizedString("已加载会话上下文。", comment: "AI tool read session context ok")
        return AIToolExecutionResult(toolCall: updated, outputText: summary)
    }

    private func executeDeleteSessionContext(_ call: AIToolCall) async -> AIToolExecutionResult {
        var ids: [String] = []
        if let single = call.parameters["context_id"]?.stringValue {
            ids.append(single)
        }
        if let arr = call.parameters["context_ids"] {
            ids.append(contentsOf: Self.parseStringArray(arr))
        }

        let outcome = await contextNoteService.deleteFromTool(ids: ids)

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(outcome.ok),
            "deleted": .bool(outcome.deleted),
            "reason": .string(outcome.reason),
            "deleted_count": .number(Double(outcome.deletedCount)),
            "active_count": .number(Double(outcome.activeCount)),
            "deleted_context_ids": .array(outcome.deletedContextIds.map { .string($0) })
        ])

        let outputText = outcome.deleted
            ? String(format: NSLocalizedString("已删除 %d 条会话上下文。", comment: "AI tool delete session context success"), outcome.deletedCount)
            : String(format: NSLocalizedString("未删除会话上下文：%@", comment: "AI tool delete session context failure"), outcome.reason)
        return AIToolExecutionResult(toolCall: updated, outputText: outputText)
    }

    private func executeRunScriptTransform(_ call: AIToolCall) async -> AIToolExecutionResult {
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
        preparedCall.parameters["input_preview"] = .string(makeToolSnippet(from: effectiveInput))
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
            let approved = await requestApprovalIfNeeded(for: preparedCall)
            guard approved else {
                var updated = preparedCall
                updated.approved = false
                updated.result = .object([
                    "ok": .bool(false),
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

    private func executeGenerateScriptPlugin(_ call: AIToolCall) async -> AIToolExecutionResult {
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

        let approved = await requestApprovalIfNeeded(for: approvalCall)
        guard approved else {
            var updated = approvalCall
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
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

    private func executeModifyScriptPlugin(_ call: AIToolCall) async -> AIToolExecutionResult {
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

        let approved = await requestApprovalIfNeeded(for: approvalCall)
        guard approved else {
            var updated = approvalCall
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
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

    private func executeDeleteScriptPlugin(_ call: AIToolCall) async -> AIToolExecutionResult {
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

        let approved = await requestApprovalIfNeeded(for: approvalCall)
        guard approved else {
            var updated = approvalCall
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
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

    private func executeListSmartRules(_ call: AIToolCall) async -> AIToolExecutionResult {
        if isSmartRuleMode {
            return smartRuleBlockedResult(
                for: call,
                error: NSLocalizedString("Smart Rule 模式禁止读取智能规则", comment: "AI tool Smart Rule restriction: list smart rules blocked"),
                outputText: NSLocalizedString("已拦截：Smart Rule 模式下不能读取智能规则。", comment: "AI tool Smart Rule restriction summary for list smart rules")
            )
        }

        let query = call.parameters["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let limit = max(1, min(100, call.parameters["limit"]?.intValue ?? 30))
        let rules = smartRuleService.listRules(query: query.isEmpty ? nil : query, limit: limit)

        var updated = call
        updated.approved = true
        updated.result = .object([
            "ok": .bool(true),
            "count": .number(Double(rules.count)),
            "rules": .array(rules.map { .object(smartRuleSummaryObject(from: $0)) })
        ])

        return AIToolExecutionResult(
            toolCall: updated,
            outputText: rules.isEmpty
                ? NSLocalizedString("未找到匹配的智能规则。", comment: "AI tool list smart rules empty result")
                : String(format: NSLocalizedString("已读取 %d 条智能规则。", comment: "AI tool list smart rules success summary"), rules.count)
        )
    }

    private func executeReadSmartRule(_ call: AIToolCall) async -> AIToolExecutionResult {
        if isSmartRuleMode {
            return smartRuleBlockedResult(
                for: call,
                error: NSLocalizedString("Smart Rule 模式禁止读取智能规则", comment: "AI tool Smart Rule restriction: read smart rule blocked"),
                outputText: NSLocalizedString("已拦截：Smart Rule 模式下不能读取智能规则。", comment: "AI tool Smart Rule restriction summary for read smart rule")
            )
        }

        do {
            let ruleID = try Self.parseSmartRuleID(from: call.parameters)
            guard let rule = smartRuleService.rule(id: ruleID) else {
                throw AISmartRuleMutationError.ruleNotFound(ruleID.uuidString)
            }

            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(true),
                "rule_id": .string(rule.id.uuidString),
                "rule": smartRuleDetailPayload(from: rule)
            ])

            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("已读取智能规则：%@", comment: "AI tool read smart rule success summary"), rule.name)
            )
        } catch {
            return smartRuleToolFailureResult(
                for: call,
                approved: false,
                action: NSLocalizedString("读取", comment: "AI tool smart rule action: read"),
                stage: "lookup",
                error: error
            )
        }
    }

    private func executeModifySmartRule(_ call: AIToolCall) async -> AIToolExecutionResult {
        if isSmartRuleMode {
            return smartRuleBlockedResult(
                for: call,
                error: NSLocalizedString("Smart Rule 模式禁止修改智能规则", comment: "AI tool Smart Rule restriction: modify smart rule blocked"),
                outputText: NSLocalizedString("已拦截：Smart Rule 模式下不能修改智能规则。", comment: "AI tool Smart Rule restriction summary for modify smart rule")
            )
        }

        let existingRule: SmartRule
        let updatedRule: SmartRule
        let preview: AISmartRuleApprovalPreview
        let changeSummary: [String]

        do {
            let ruleID = try Self.parseSmartRuleID(from: call.parameters)
            guard let currentRule = smartRuleService.rule(id: ruleID) else {
                throw AISmartRuleMutationError.ruleNotFound(ruleID.uuidString)
            }

            let mergedParameters = try mergedSmartRuleParameters(for: currentRule, with: call.parameters)
            let draft = try Self.parseSmartRuleDraft(parameters: mergedParameters)
            var candidate = try smartRuleService.buildRule(from: draft)
            candidate.id = currentRule.id
            candidate.createdAt = currentRule.createdAt
            candidate.updatedAt = currentRule.updatedAt

            existingRule = currentRule
            updatedRule = candidate
            preview = smartRuleService.makeApprovalPreview(for: candidate)
            changeSummary = makeSmartRuleChangeSummary(from: currentRule, to: candidate)
        } catch {
            return smartRuleToolFailureResult(
                for: call,
                approved: false,
                action: NSLocalizedString("修改", comment: "AI tool smart rule action: modify"),
                stage: "prepare",
                error: error
            )
        }

        var approvalCall = call
        approvalCall.parameters["rule_id"] = .string(existingRule.id.uuidString)
        approvalCall.parameters["rule_name"] = .string(updatedRule.name)
        approvalCall.parameters["existing_rule_name"] = .string(existingRule.name)
        approvalCall.parameters["is_enabled"] = .bool(updatedRule.isEnabled)
        approvalCall.parameters["existing_is_enabled"] = .bool(existingRule.isEnabled)
        approvalCall.parameters["condition_logic"] = .string(updatedRule.conditionLogic.rawValue)
        approvalCall.parameters["existing_condition_logic"] = .string(existingRule.conditionLogic.rawValue)
        approvalCall.parameters["condition_count"] = .number(Double(updatedRule.conditions.count))
        approvalCall.parameters["existing_condition_count"] = .number(Double(existingRule.conditions.count))
        approvalCall.parameters["action_count"] = .number(Double(updatedRule.actions.count))
        approvalCall.parameters["existing_action_count"] = .number(Double(existingRule.actions.count))
        approvalCall.parameters["contains_ai_automation"] = .bool(preview.containsAIAutomation)
        approvalCall.parameters["contains_network_plugin"] = .bool(preview.containsNetworkPlugin)
        approvalCall.parameters["smart_rule_preview"] = smartRulePreviewPayload(from: preview)
        approvalCall.parameters["smart_rule_change_summary"] = .array(changeSummary.map(AIJSONValue.string))

        let approved = await requestApprovalIfNeeded(for: approvalCall)
        guard approved else {
            var updated = approvalCall
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("用户取消修改智能规则", comment: "AI tool modify smart rule cancelled by user"))
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: NSLocalizedString("已取消修改智能规则。", comment: "AI tool modify smart rule cancelled summary")
            )
        }

        guard let savedRule = smartRuleService.updateRule(updatedRule) else {
            return smartRuleToolFailureResult(
                for: approvalCall,
                approved: true,
                action: NSLocalizedString("修改", comment: "AI tool smart rule action: modify"),
                stage: "apply",
                error: AISmartRuleMutationError.ruleNotFound(existingRule.id.uuidString)
            )
        }

        var updated = approvalCall
        updated.approved = true
        updated.result = .object([
            "ok": .bool(true),
            "rule_id": .string(savedRule.id.uuidString),
            "rule_name": .string(savedRule.name),
            "is_enabled": .bool(savedRule.isEnabled),
            "condition_logic": .string(savedRule.conditionLogic.rawValue),
            "condition_count": .number(Double(savedRule.conditions.count)),
            "action_count": .number(Double(savedRule.actions.count)),
            "updated_at": iso8601Payload(from: savedRule.updatedAt),
            "contains_ai_automation": .bool(preview.containsAIAutomation)
        ])

        return AIToolExecutionResult(
            toolCall: updated,
            outputText: String(format: NSLocalizedString("智能规则修改成功：%@", comment: "AI tool modify smart rule success summary"), savedRule.name)
        )
    }

    private func executeDeleteSmartRule(_ call: AIToolCall) async -> AIToolExecutionResult {
        if isSmartRuleMode {
            return smartRuleBlockedResult(
                for: call,
                error: NSLocalizedString("Smart Rule 模式禁止删除智能规则", comment: "AI tool Smart Rule restriction: delete smart rule blocked"),
                outputText: NSLocalizedString("已拦截：Smart Rule 模式下不能删除智能规则。", comment: "AI tool Smart Rule restriction summary for delete smart rule")
            )
        }

        let rule: SmartRule
        do {
            let ruleID = try Self.parseSmartRuleID(from: call.parameters)
            guard let existingRule = smartRuleService.rule(id: ruleID) else {
                throw AISmartRuleMutationError.ruleNotFound(ruleID.uuidString)
            }
            rule = existingRule
        } catch {
            return smartRuleToolFailureResult(
                for: call,
                approved: false,
                action: NSLocalizedString("删除", comment: "AI tool smart rule action: delete"),
                stage: "lookup",
                error: error
            )
        }

        let preview = smartRuleService.makeApprovalPreview(for: rule)
        var approvalCall = call
        approvalCall.parameters["rule_id"] = .string(rule.id.uuidString)
        approvalCall.parameters["rule_name"] = .string(rule.name)
        approvalCall.parameters["is_enabled"] = .bool(rule.isEnabled)
        approvalCall.parameters["condition_logic"] = .string(rule.conditionLogic.rawValue)
        approvalCall.parameters["condition_count"] = .number(Double(rule.conditions.count))
        approvalCall.parameters["action_count"] = .number(Double(rule.actions.count))
        approvalCall.parameters["smart_rule_preview"] = smartRulePreviewPayload(from: preview)

        let approved = await requestApprovalIfNeeded(for: approvalCall)
        guard approved else {
            var updated = approvalCall
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("用户取消删除智能规则", comment: "AI tool delete smart rule cancelled by user"))
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: NSLocalizedString("已取消删除智能规则。", comment: "AI tool delete smart rule cancelled summary")
            )
        }

        guard let deletedRule = smartRuleService.deleteRule(id: rule.id) else {
            return smartRuleToolFailureResult(
                for: approvalCall,
                approved: true,
                action: NSLocalizedString("删除", comment: "AI tool smart rule action: delete"),
                stage: "apply",
                error: AISmartRuleMutationError.ruleNotFound(rule.id.uuidString)
            )
        }

        var updated = approvalCall
        updated.approved = true
        updated.result = .object([
            "ok": .bool(true),
            "deleted_rule_id": .string(deletedRule.id.uuidString),
            "deleted_rule_name": .string(deletedRule.name)
        ])

        return AIToolExecutionResult(
            toolCall: updated,
            outputText: String(format: NSLocalizedString("智能规则删除成功：%@", comment: "AI tool delete smart rule success summary"), deletedRule.name)
        )
    }

    private func executeGenerateSmartRule(_ call: AIToolCall) async -> AIToolExecutionResult {
        if isSmartRuleMode {
            return smartRuleBlockedResult(
                for: call,
                error: NSLocalizedString("Smart Rule 模式禁止创建智能规则", comment: "AI tool Smart Rule restriction: create smart rule blocked"),
                outputText: NSLocalizedString("已拦截：Smart Rule 模式下不能创建新的智能规则。", comment: "AI tool Smart Rule restriction summary for create smart rule")
            )
        }

        let draft: AISmartRuleDraft
        let rule: SmartRule
        let preview: AISmartRuleApprovalPreview
        do {
            draft = try Self.parseSmartRuleDraft(parameters: call.parameters)
            rule = try smartRuleService.buildRule(from: draft)
            preview = smartRuleService.makeApprovalPreview(for: rule)
        } catch {
            return smartRuleToolFailureResult(
                for: call,
                approved: false,
                action: NSLocalizedString("创建", comment: "AI tool smart rule action: create"),
                stage: "prepare",
                error: error
            )
        }

        var approvalCall = call
        approvalCall.parameters["rule_name"] = .string(rule.name)
        approvalCall.parameters["is_enabled"] = .bool(rule.isEnabled)
        approvalCall.parameters["condition_logic"] = .string(rule.conditionLogic.rawValue)
        approvalCall.parameters["condition_count"] = .number(Double(rule.conditions.count))
        approvalCall.parameters["action_count"] = .number(Double(rule.actions.count))
        approvalCall.parameters["contains_ai_automation"] = .bool(preview.containsAIAutomation)
        approvalCall.parameters["contains_network_plugin"] = .bool(preview.containsNetworkPlugin)
        approvalCall.parameters["smart_rule_preview"] = smartRulePreviewPayload(from: preview)

        let approved = await requestApprovalIfNeeded(for: approvalCall)
        guard approved else {
            var updated = approvalCall
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(NSLocalizedString("用户取消创建智能规则", comment: "AI tool create smart rule cancelled by user"))
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: NSLocalizedString("已取消创建智能规则。", comment: "AI tool create smart rule cancelled summary")
            )
        }

        do {
            let savedRule = try smartRuleService.addAIGeneratedRule(from: draft)
            var updated = approvalCall
            updated.approved = true
            updated.result = .object([
                "ok": .bool(true),
                "rule_id": .string(savedRule.id.uuidString),
                "rule_name": .string(savedRule.name),
                "is_enabled": .bool(savedRule.isEnabled),
                "condition_logic": .string(savedRule.conditionLogic.rawValue),
                "condition_count": .number(Double(savedRule.conditions.count)),
                "action_count": .number(Double(savedRule.actions.count)),
                "contains_ai_automation": .bool(preview.containsAIAutomation)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(
                    format: NSLocalizedString("智能规则创建成功：%@", comment: "AI tool create smart rule success summary"),
                    savedRule.name
                )
            )
        } catch {
            return smartRuleToolFailureResult(
                for: approvalCall,
                approved: true,
                action: NSLocalizedString("创建", comment: "AI tool smart rule action: create"),
                stage: "save",
                error: error
            )
        }
    }

    private func requestApprovalIfNeeded(for call: AIToolCall) async -> Bool {
        guard !Task.isCancelled else { return false }
        if currentExecutionContext?.autoApprove == true {
            return true
        }
        var handler = currentExecutionContext?.approvalHandler
        #if DEBUG
        if currentExecutionContext == nil {
            handler = await MainActor.run { approvalHandler }
        }
        #endif
        guard !Task.isCancelled, let handler else { return false }
        let approved = await handler(call)
        return approved && !Task.isCancelled
    }

    private var currentExecutionContext: AIToolExecutionContext? {
        AIToolExecutionContextScope.current
    }

    private var sourceScope: AIToolScopedSource? {
        currentExecutionContext?.scopedSource
    }

    private var isSmartRuleMode: Bool {
        currentExecutionContext?.mode == .smartRule
    }

    private func smartRuleBlockedResult(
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

    private func looksLikeSearchRuleItem(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard trimmed.hasPrefix("/") else { return false }
        let knownPrefixes = [
            "/app:", "/type:", "/date:", "/lang:", "/len:", "/size:",
            "/-app:", "/-type:", "/-date:", "/-lang:", "/-len:", "/-size:"
        ]
        return knownPrefixes.contains { trimmed.hasPrefix($0) }
    }

    private func makeToolSnippet(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var snippet = trimmed
        if snippet.count > maxToolSnippetCharacters {
            snippet = String(snippet.prefix(maxToolSnippetCharacters))
        }
        return snippet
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

    private func smartRuleToolFailureResult(
        for call: AIToolCall,
        approved: Bool,
        action: String,
        stage: String,
        error: Error
    ) -> AIToolExecutionResult {
        var updated = call
        updated.approved = approved
        updated.result = .object([
            "ok": .bool(false),
            "stage": .string(stage),
            "error": .string(error.localizedDescription)
        ])
        return AIToolExecutionResult(
            toolCall: updated,
            outputText: String(
                format: NSLocalizedString("智能规则%@失败：%@", comment: "AI tool smart rule action failure summary"),
                action,
                error.localizedDescription
            )
        )
    }

    private func smartRuleSummaryObject(from rule: SmartRule) -> [String: AIJSONValue] {
        [
            "rule_id": .string(rule.id.uuidString),
            "rule_name": .string(rule.name),
            "is_enabled": .bool(rule.isEnabled),
            "condition_logic": .string(rule.conditionLogic.rawValue),
            "condition_count": .number(Double(rule.conditions.count)),
            "action_count": .number(Double(rule.actions.count)),
            "created_at": iso8601Payload(from: rule.createdAt),
            "updated_at": iso8601Payload(from: rule.updatedAt)
        ]
    }

    private func smartRuleDetailPayload(from rule: SmartRule) -> AIJSONValue {
        var object = smartRuleSummaryObject(from: rule)
        object["conditions"] = .array(rule.conditions.map(smartRuleConditionPayload))
        object["actions"] = .array(rule.actions.map(smartRuleActionPayload))
        object["raw_json"] = .object(smartRuleEditableParameters(from: rule))
        return .object(object)
    }

    private func smartRuleEditableParameters(from rule: SmartRule) -> [String: AIJSONValue] {
        [
            "rule_name": .string(rule.name),
            "is_enabled": .bool(rule.isEnabled),
            "condition_logic": .string(rule.conditionLogic.rawValue),
            "conditions": .array(rule.conditions.map(smartRuleConditionPayload)),
            "actions": .array(rule.actions.map(smartRuleActionPayload))
        ]
    }

    private func mergedSmartRuleParameters(
        for existingRule: SmartRule,
        with parameters: [String: AIJSONValue]
    ) throws -> [String: AIJSONValue] {
        let normalizedParameters = Self.normalizeKeys(parameters)
        if let newRuleObject = try Self.parseSmartRuleRuleObject(normalizedParameters["new_rule"]) {
            return newRuleObject
        }

        let hasAnyChange = ["rule_name", "name", "is_enabled", "enabled", "condition_logic", "logic", "conditions", "actions"].contains {
            normalizedParameters[$0] != nil
        }
        guard hasAnyChange else {
            throw AISmartRuleMutationError.missingUpdatePayload
        }

        var merged = smartRuleEditableParameters(from: existingRule)
        if let value = normalizedParameters["rule_name"] ?? normalizedParameters["name"] {
            merged["rule_name"] = value
        }
        if let value = normalizedParameters["is_enabled"] ?? normalizedParameters["enabled"] {
            merged["is_enabled"] = value
        }
        if let value = normalizedParameters["condition_logic"] ?? normalizedParameters["logic"] {
            merged["condition_logic"] = value
        }
        if let value = normalizedParameters["conditions"] {
            merged["conditions"] = value
        }
        if let value = normalizedParameters["actions"] {
            merged["actions"] = value
        }
        return merged
    }

    private func smartRuleConditionPayload(_ condition: RuleCondition) -> AIJSONValue {
        switch condition {
        case .contentContains(let text):
            return .object([
                "type": .string("content_contains"),
                "text": .string(text)
            ])
        case .contentMatches(let pattern):
            return .object([
                "type": .string("content_matches"),
                "text": .string(pattern)
            ])
        case .contentType(let type):
            return .object([
                "type": .string("content_type"),
                "content_type": .string(type)
            ])
        case .sourceApp(let app):
            return .object([
                "type": .string("source_app"),
                "text": .string(app)
            ])
        case .contentLength(let compareOp, let length):
            return .object([
                "type": .string("content_length"),
                "compare_op": .string(compareOp.rawValue),
                "length": .number(Double(length))
            ])
        case .hasCustomTitle:
            return .object([
                "type": .string("has_custom_title")
            ])
        }
    }

    private func smartRuleActionPayload(_ action: RuleAction) -> AIJSONValue {
        switch action {
        case .addTag(let value):
            return .object([
                "type": .string("add_tag"),
                "value": .string(value)
            ])
        case .markSensitive:
            return .object([
                "type": .string("mark_sensitive")
            ])
        case .autoDelete(let minutes):
            return .object([
                "type": .string("auto_delete"),
                "minutes": .number(Double(minutes))
            ])
        case .transform(let value):
            if let pluginID = RuleAction.scriptPluginId(fromTransformValue: value) {
                return .object([
                    "type": .string("script_plugin"),
                    "plugin_id": .string(pluginID)
                ])
            }
            return .object([
                "type": .string("transform"),
                "transform": .string(value)
            ])
        case .aiPrompt(let prompt):
            return .object([
                "type": .string("ai_prompt"),
                "prompt": .string(prompt)
            ])
        case .ignore:
            return .object([
                "type": .string("ignore")
            ])
        }
    }

    private func makeSmartRuleChangeSummary(from oldRule: SmartRule, to newRule: SmartRule) -> [String] {
        var changes: [String] = []

        if oldRule.name != newRule.name {
            changes.append(String(format: NSLocalizedString("名称：%@ -> %@", comment: "AI tool smart rule change summary: name"), oldRule.name, newRule.name))
        }
        if oldRule.isEnabled != newRule.isEnabled {
            let oldStatus = oldRule.isEnabled
                ? NSLocalizedString("启用", comment: "AI tool smart rule status enabled")
                : NSLocalizedString("关闭", comment: "AI tool smart rule status disabled")
            let newStatus = newRule.isEnabled
                ? NSLocalizedString("启用", comment: "AI tool smart rule status enabled")
                : NSLocalizedString("关闭", comment: "AI tool smart rule status disabled")
            changes.append(String(format: NSLocalizedString("状态：%@ -> %@", comment: "AI tool smart rule change summary: enabled state"), oldStatus, newStatus))
        }
        if oldRule.conditionLogic != newRule.conditionLogic {
            let oldLogic = oldRule.conditionLogic == .all
                ? NSLocalizedString("全部满足", comment: "AI tool smart rule logic all")
                : NSLocalizedString("任一满足", comment: "AI tool smart rule logic any")
            let newLogic = newRule.conditionLogic == .all
                ? NSLocalizedString("全部满足", comment: "AI tool smart rule logic all")
                : NSLocalizedString("任一满足", comment: "AI tool smart rule logic any")
            changes.append(String(format: NSLocalizedString("条件逻辑：%@ -> %@", comment: "AI tool smart rule change summary: logic"), oldLogic, newLogic))
        }
        if oldRule.conditions != newRule.conditions {
            if oldRule.conditions.count != newRule.conditions.count {
                changes.append(String(format: NSLocalizedString("条件：%d 项 -> %d 项", comment: "AI tool smart rule change summary: condition count"), oldRule.conditions.count, newRule.conditions.count))
            } else {
                changes.append(String(format: NSLocalizedString("条件内容已更新（共 %d 项）", comment: "AI tool smart rule change summary: condition content updated"), newRule.conditions.count))
            }
        }
        if oldRule.actions != newRule.actions {
            if oldRule.actions.count != newRule.actions.count {
                changes.append(String(format: NSLocalizedString("动作：%d 项 -> %d 项", comment: "AI tool smart rule change summary: action count"), oldRule.actions.count, newRule.actions.count))
            } else {
                changes.append(String(format: NSLocalizedString("动作内容已更新（共 %d 项）", comment: "AI tool smart rule change summary: action content updated"), newRule.actions.count))
            }
        }

        if changes.isEmpty {
            changes.append(NSLocalizedString("未检测到结构变化，将重新保存当前规则。", comment: "AI tool smart rule change summary: no structural change"))
        }

        return Array(changes.prefix(5))
    }

    private func iso8601Payload(from date: Date?) -> AIJSONValue {
        guard let date else { return .null }
        return .string(Self.smartRuleDateFormatter.string(from: date))
    }

    private static let smartRuleDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private func smartRulePreviewPayload(from preview: AISmartRuleApprovalPreview) -> AIJSONValue {
        .object([
            "rule_name": .string(preview.ruleName),
            "is_enabled": .bool(preview.isEnabled),
            "condition_logic_text": .string(preview.conditionLogicText),
            "conditions": .array(preview.conditions.map { row in
                var object: [String: AIJSONValue] = [
                    "icon": .string(row.icon),
                    "title": .string(row.title)
                ]
                object["detail"] = row.detail.map(AIJSONValue.string) ?? .null
                return .object(object)
            }),
            "actions": .array(preview.actions.map { row in
                var object: [String: AIJSONValue] = [
                    "icon": .string(row.icon),
                    "title": .string(row.title)
                ]
                object["detail"] = row.detail.map(AIJSONValue.string) ?? .null
                return .object(object)
            }),
            "warnings": .array(preview.warnings.map { warning in
                .object([
                    "icon": .string(warning.icon),
                    "title": .string(warning.title),
                    "detail": .string(warning.detail)
                ])
            }),
            "contains_ai_automation": .bool(preview.containsAIAutomation),
            "contains_network_plugin": .bool(preview.containsNetworkPlugin)
        ])
    }

    // MARK: - Web Search

    private func executeWebSearch(_ call: AIToolCall) async -> AIToolExecutionResult {
        let query = call.parameters["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !query.isEmpty else {
            var updated = call
            updated.result = .object([
                "ok": .bool(false),
                "error": .string("query 不能为空")
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: "搜索失败：query 不能为空")
        }

        let numResults = call.parameters["num_results"]?.intValue ?? 8

        do {
            let result = try await webToolService.search(query: query, numResults: numResults)
            var content = result.content
            if content.count > maxWebContentCharacters {
                content = String(content.prefix(maxWebContentCharacters)) + "\n\n[内容已截断]"
            }

            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(true),
                "query": .string(query),
                "content": .string(content)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("网页搜索完成：%@", comment: "AI tool web search success"), query)
            )
        } catch {
            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(false),
                "error": .string(error.localizedDescription)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("网页搜索失败：%@", comment: "AI tool web search failure"), error.localizedDescription)
            )
        }
    }

    // MARK: - Web Fetch

    private func executeWebFetch(_ call: AIToolCall) async -> AIToolExecutionResult {
        let urlString = call.parameters["url"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !urlString.isEmpty else {
            var updated = call
            updated.result = .object([
                "ok": .bool(false),
                "error": .string("url 不能为空")
            ])
            return AIToolExecutionResult(toolCall: updated, outputText: "抓取失败：url 不能为空")
        }

        let format = call.parameters["format"]?.stringValue ?? "markdown"

        do {
            let result = try await webToolService.fetch(url: urlString, format: format)
            var content = result.content
            if content.count > maxWebContentCharacters {
                content = String(content.prefix(maxWebContentCharacters)) + "\n\n[内容已截断]"
            }

            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(true),
                "url": .string(result.url),
                "content_type": .string(result.contentType),
                "content": .string(content)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("网页抓取完成：%@", comment: "AI tool web fetch success"), result.url)
            )
        } catch {
            var updated = call
            updated.approved = true
            updated.result = .object([
                "ok": .bool(false),
                "url": .string(urlString),
                "error": .string(error.localizedDescription)
            ])
            return AIToolExecutionResult(
                toolCall: updated,
                outputText: String(format: NSLocalizedString("网页抓取失败：%@", comment: "AI tool web fetch failure"), error.localizedDescription)
            )
        }
    }
}
