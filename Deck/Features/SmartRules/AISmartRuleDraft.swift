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
            return NSLocalizedString("rule_name 不能为空", comment: "AI smart rule error: empty rule name")
        case .missingConditions:
            return NSLocalizedString("conditions 不能为空", comment: "AI smart rule error: missing conditions")
        case .missingActions:
            return NSLocalizedString("actions 不能为空", comment: "AI smart rule error: missing actions")
        case .invalidConditionType(let type):
            return String(format: NSLocalizedString("不支持的条件类型：%@", comment: "AI smart rule error: invalid condition type"), type)
        case .emptyConditionValue(let type):
            return String(format: NSLocalizedString("条件 %@ 缺少有效内容", comment: "AI smart rule error: empty condition value"), type)
        case .invalidContentType(let type):
            return String(format: NSLocalizedString("不支持的内容类型：%@", comment: "AI smart rule error: invalid content type"), type)
        case .invalidLength(let length):
            return String(format: NSLocalizedString("内容长度条件无效：%d", comment: "AI smart rule error: invalid length"), length)
        case .invalidActionType(let type):
            return String(format: NSLocalizedString("不支持的动作类型：%@", comment: "AI smart rule error: invalid action type"), type)
        case .emptyTagName:
            return NSLocalizedString("add_tag 动作缺少标签名", comment: "AI smart rule error: empty tag name")
        case .invalidAutoDeleteMinutes(let minutes):
            return String(format: NSLocalizedString("auto_delete 分钟数无效：%d", comment: "AI smart rule error: invalid auto delete minutes"), minutes)
        case .invalidTransform(let transform):
            return String(format: NSLocalizedString("不支持的内置转换：%@", comment: "AI smart rule error: invalid transform"), transform)
        case .pluginNotFound(let pluginId):
            return String(format: NSLocalizedString("脚本插件不存在：%@", comment: "AI smart rule error: plugin not found"), pluginId)
        case .emptyAIPrompt:
            return NSLocalizedString("ai_prompt 动作的提示词不能为空", comment: "AI smart rule error: empty AI prompt")
        }
    }
}
