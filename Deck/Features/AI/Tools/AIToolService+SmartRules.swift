// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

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

extension AIToolService {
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

    func executeListSmartRules(_ call: AIToolCall) async -> AIToolExecutionResult {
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

    func executeReadSmartRule(_ call: AIToolCall) async -> AIToolExecutionResult {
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

    func executeModifySmartRule(_ call: AIToolCall) async -> AIToolExecutionResult {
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

        let approved = await mayRun(approvalCall, risk: risk(of: updatedRule))
        guard approved else {
            var updated = approvalCall
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "denied": .bool(true),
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

    func executeDeleteSmartRule(_ call: AIToolCall) async -> AIToolExecutionResult {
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

        let approved = await mayRun(approvalCall, risk: .destroys)
        guard approved else {
            var updated = approvalCall
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "denied": .bool(true),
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

    func executeGenerateSmartRule(_ call: AIToolCall) async -> AIToolExecutionResult {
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

        let approved = await mayRun(approvalCall, risk: risk(of: rule))
        guard approved else {
            var updated = approvalCall
            updated.approved = false
            updated.result = .object([
                "ok": .bool(false),
                "denied": .bool(true),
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
}
