// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

// MARK: - Rule Evaluation Context

/// Captures clipboard item fields once per rule pass so each condition does not
/// repeatedly traverse observable properties or rebuild NSString ranges.
struct RuleEvaluationContext {
    let searchText: String
    let appName: String
    let itemTypeRawValue: String
    let contentLength: Int
    let hasCustomTitle: Bool
    private let cachedSearchTextRange: NSRange?

    init(item: ClipboardItem, precomputeSearchTextRange: Bool = true) {
        let text = item.searchText
        self.searchText = text
        self.appName = item.appName
        self.itemTypeRawValue = item.itemType.rawValue
        self.contentLength = item.contentLength
        self.hasCustomTitle = item.displayTitle != nil
        self.cachedSearchTextRange = precomputeSearchTextRange
            ? NSRange(text.startIndex..., in: text)
            : nil
    }

    func fullSearchTextRange() -> NSRange {
        if let cachedSearchTextRange {
            return cachedSearchTextRange
        }
        return NSRange(searchText.startIndex..., in: searchText)
    }
}

// MARK: - Rule Condition

enum RuleCondition: Codable, Equatable {
    case contentContains(String)
    case contentMatches(String)  // Regex
    case contentType(String)     // text, image, file, url, code, color
    case sourceApp(String)
    case contentLength(CompareOp, Int)
    case hasCustomTitle
    
    enum CompareOp: String, Codable {
        case greaterThan = ">"
        case lessThan = "<"
        case equals = "="
    }
    
    var displayText: String {
        switch self {
        case .contentContains(let text):
            return String(format: NSLocalizedString("内容包含「%@」", comment: "Rule condition display: content contains"), text)
        case .contentMatches(let pattern):
            return String(format: NSLocalizedString("内容匹配正则「%@」", comment: "Rule condition display: content matches regex"), pattern)
        case .contentType(let type):
            return String(format: NSLocalizedString("类型为「%@」", comment: "Rule condition display: content type"), type)
        case .sourceApp(let app):
            return String(format: NSLocalizedString("来源应用为「%@」", comment: "Rule condition display: source app"), app)
        case .contentLength(let op, let length):
            return String(format: NSLocalizedString("内容长度 %@ %d", comment: "Rule condition display: content length"), op.rawValue, length)
        case .hasCustomTitle:
            return NSLocalizedString("拥有自定义标题", comment: "Rule condition display: has custom title")
        }
    }
    
    var shortDisplayText: String {
        switch self {
        case .contentContains(let text):
            let short = text.count > 10 ? String(text.prefix(10)) + "..." : text
            return String(format: NSLocalizedString("含「%@」", comment: "Rule condition short: contains"), short)
        case .contentMatches:
            return NSLocalizedString("正则匹配", comment: "Rule condition short: regex")
        case .contentType(let type):
            return String(format: NSLocalizedString("类型:%@", comment: "Rule condition short: type"), type)
        case .sourceApp(let app):
            let short = app.count > 8 ? String(app.prefix(8)) + "..." : app
            return String(format: NSLocalizedString("应用:%@", comment: "Rule condition short: app"), short)
        case .contentLength(let op, let length):
            return String(format: NSLocalizedString("长度%@%d", comment: "Rule condition short: length compare"), op.rawValue, length)
        case .hasCustomTitle:
            return NSLocalizedString("已命名", comment: "Rule condition short: has custom title")
        }
    }

    var iconName: String {
        switch self {
        case .contentContains:
            return "text.magnifyingglass"
        case .contentMatches:
            return "asterisk.circle"
        case .contentType:
            return "square.stack.3d.down.right"
        case .sourceApp:
            return "app.badge"
        case .contentLength:
            return "ruler"
        case .hasCustomTitle:
            return "text.badge.star"
        }
    }
    
    func evaluate(item: ClipboardItem) -> Bool {
        evaluate(context: RuleEvaluationContext(item: item))
    }

    func evaluate(context: RuleEvaluationContext) -> Bool {
        switch self {
        case .contentContains(let text):
            return context.searchText.localizedCaseInsensitiveContains(text)
            
        case .contentMatches(let pattern):
            guard let regex = RegexCache.shared.regex(for: pattern) else {
                return false
            }
            return regex.firstMatch(in: context.searchText, range: context.fullSearchTextRange()) != nil
            
        case .contentType(let type):
            return context.itemTypeRawValue == type
            
        case .sourceApp(let app):
            return context.appName.localizedCaseInsensitiveContains(app)
            
        case .contentLength(let op, let length):
            switch op {
            case .greaterThan: return context.contentLength > length
            case .lessThan: return context.contentLength < length
            case .equals: return context.contentLength == length
            }
        case .hasCustomTitle:
            return context.hasCustomTitle
        }
    }
}

// MARK: - Rule Action

enum RuleAction: Codable, Equatable {
    case addTag(String)
    case markSensitive
    case autoDelete(Int)  // Minutes
    case transform(String)  // TransformType stableCode or script-plugin marker
    case aiPrompt(String)  // Smart Rule AI automation prompt
    case ignore  // Don't save to history

    private static let scriptPluginTransformPrefix = "script_plugin:"

    static func scriptPluginTransformValue(pluginId: String) -> String {
        scriptPluginTransformPrefix + pluginId
    }

    static func scriptPluginId(fromTransformValue value: String) -> String? {
        guard value.hasPrefix(scriptPluginTransformPrefix) else { return nil }
        let pluginId = String(value.dropFirst(scriptPluginTransformPrefix.count))
        return pluginId.isEmpty ? nil : pluginId
    }
    
    var displayText: String {
        switch self {
        case .addTag(let tag):
            return String(format: NSLocalizedString("添加标签「%@」", comment: "Rule action display: add tag"), tag)
        case .markSensitive:
            return NSLocalizedString("标记为敏感", comment: "Rule action display: mark sensitive")
        case .autoDelete(let minutes):
            if minutes >= 60 {
                return String.localizedStringWithFormat(NSLocalizedString("%d 小时后自动删除", comment: "Rule action display: auto delete in hours"), minutes / 60)
            }
            return String.localizedStringWithFormat(NSLocalizedString("%d 分钟后自动删除", comment: "Rule action display: auto delete in minutes"), minutes)
        case .transform(let type):
            let displayType = Self.transformDisplayName(type)
            return String(format: NSLocalizedString("应用转换「%@」", comment: "Rule action display: apply transform"), displayType)
        case .aiPrompt(let prompt):
            let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return NSLocalizedString("AI 自动化（未设置 Prompt）", comment: "Rule action display: AI automation without prompt")
            }
            let preview = trimmed.count > 18 ? String(trimmed.prefix(18)) + "..." : trimmed
            return String(format: NSLocalizedString("AI 自动化「%@」", comment: "Rule action display: AI automation"), preview)
        case .ignore:
            return NSLocalizedString("不保存到历史", comment: "Rule action display: ignore")
        }
    }
    
    var shortDisplayText: String {
        switch self {
        case .addTag(let tag):
            let short = tag.count > 6 ? String(tag.prefix(6)) + "..." : tag
            return String(format: NSLocalizedString("+%@", comment: "Rule action short: add tag"), short)
        case .markSensitive:
            return NSLocalizedString("敏感", comment: "Rule action short: sensitive")
        case .autoDelete(let minutes):
            if minutes >= 60 {
                return String(format: NSLocalizedString("%dh删除", comment: "Rule action short: delete in hours"), minutes / 60)
            }
            return String(format: NSLocalizedString("%dm删除", comment: "Rule action short: delete in minutes"), minutes)
        case .transform(let value):
            if Self.scriptPluginId(fromTransformValue: value) != nil {
                return NSLocalizedString("脚本插件", comment: "Rule action short: script plugin")
            }
            return NSLocalizedString("转换", comment: "Rule action short: transform")
        case .aiPrompt:
            return NSLocalizedString("AI", comment: "Rule action short: AI automation")
        case .ignore:
            return NSLocalizedString("忽略", comment: "Rule action short: ignore")
        }
    }

    var iconName: String {
        switch self {
        case .addTag:
            return "tag"
        case .markSensitive:
            return "lock.shield"
        case .autoDelete:
            return "timer"
        case .transform(let value):
            return Self.scriptPluginId(fromTransformValue: value) == nil
                ? "wand.and.stars"
                : "puzzlepiece.extension"
        case .aiPrompt:
            return "sparkles"
        case .ignore:
            return "eye.slash"
        }
    }

    var aiPromptValue: String? {
        guard case .aiPrompt(let prompt) = self else { return nil }
        return prompt
    }

    private static func transformDisplayName(_ raw: String) -> String {
        if let pluginId = scriptPluginId(fromTransformValue: raw) {
            let pluginName = ScriptPluginService.shared.pluginDisplayName(for: pluginId) ?? pluginId
            let pluginPrefix = NSLocalizedString("脚本插件", comment: "Script plugins")
            return "\(pluginPrefix): \(pluginName)"
        }
        if let stable = TransformType.fromStableCode(raw) {
            return NSLocalizedString(stable.rawValue, comment: "Transform type display name")
        }
        if let legacy = TransformType(rawValue: raw) {
            return NSLocalizedString(legacy.rawValue, comment: "Transform type display name")
        }
        return raw
    }
}

// MARK: - Smart Rule

struct SmartRule: Identifiable, Codable {
    var id = UUID()
    var name: String
    var isEnabled: Bool = true
    var conditions: [RuleCondition]
    var conditionLogic: ConditionLogic = .all  // all = AND, any = OR
    var actions: [RuleAction]
    var createdAt: Date = Date()
    var updatedAt: Date? = nil

    enum ConditionLogic: String, Codable {
        case all  // AND
        case any  // OR
    }

    func evaluate(item: ClipboardItem) -> Bool {
        evaluate(context: RuleEvaluationContext(item: item))
    }

    func evaluate(context: RuleEvaluationContext) -> Bool {
        guard isEnabled else { return false }
        guard !conditions.isEmpty else { return false }

        switch conditionLogic {
        case .all:
            return conditions.allSatisfy { $0.evaluate(context: context) }
        case .any:
            return conditions.contains { $0.evaluate(context: context) }
        }
    }
}
