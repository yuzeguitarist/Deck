// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

struct AISmartRuleDraft: Sendable {
    struct ConditionDraft: Sendable {
        let type: String
        let text: String?
        let contentType: String?
        let compareOp: RuleCondition.CompareOp?
        let length: Int?
    }

    struct ActionDraft: Sendable {
        let type: String
        let value: String?
        let minutes: Int?
        let transform: String?
        let pluginId: String?
        let prompt: String?
    }

    let ruleName: String
    let isEnabled: Bool
    let conditionLogic: SmartRule.ConditionLogic
    let conditions: [ConditionDraft]
    let actions: [ActionDraft]
}

struct AISmartRuleApprovalPreview: Sendable {
    struct Row: Sendable {
        let icon: String
        let title: String
        let detail: String?
    }

    struct Warning: Sendable {
        let icon: String
        let title: String
        let detail: String
    }

    let ruleName: String
    let isEnabled: Bool
    let conditionLogicText: String
    let conditions: [Row]
    let actions: [Row]
    let warnings: [Warning]
    let containsAIAutomation: Bool
    let containsNetworkPlugin: Bool
}

enum AISmartRuleDraftError: LocalizedError {
    case emptyRuleName
    case missingConditions
    case missingActions
    case invalidConditionType(String)
    case emptyConditionValue(String)
    case invalidContentType(String)
    case invalidLength(Int)
    case invalidActionType(String)
    case emptyTagName
    case invalidAutoDeleteMinutes(Int)
    case invalidTransform(String)
    case pluginNotFound(String)
    case emptyAIPrompt

    var errorDescription: String? {
        switch self {
        case .emptyRuleName:
            return "rule_name cannot be empty"
        case .missingConditions:
            return "conditions can't be empty"
        case .missingActions:
            return "actions cannot be empty"
        case .invalidConditionType(let type):
            return String(format: "Unsupported condition type: %@", type)
        case .emptyConditionValue(let type):
            return String(format: "Condition %@ is missing a valid value", type)
        case .invalidContentType(let type):
            return String(format: "Unsupported content type: %@", type)
        case .invalidLength(let length):
            return String(format: "Invalid content length condition: %d", length)
        case .invalidActionType(let type):
            return String(format: "Unsupported action type: %@", type)
        case .emptyTagName:
            return "add_tag action is missing a tag name"
        case .invalidAutoDeleteMinutes(let minutes):
            return String(format: "Invalid auto_delete minutes: %d", minutes)
        case .invalidTransform(let transform):
            return String(format: "Unsupported built-in transform: %@", transform)
        case .pluginNotFound(let pluginId):
            return String(format: "Script plugin not found: %@", pluginId)
        case .emptyAIPrompt:
            return "Prompt for ai_prompt action cannot be empty"
        }
    }
}
