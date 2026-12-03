// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Smart rules for automatic clipboard processing

import Foundation
import SwiftUI

// MARK: - Regex Cache

/// Regex cache, so patterns are not recompiled on every match
/// Thread-safe; NSCache avoids the risk of copying/moving locks
final class RegexCache: @unchecked Sendable {
    nonisolated static let shared = RegexCache()

    nonisolated(unsafe) private let cache: NSCache<NSString, NSRegularExpression>

    nonisolated private init() {
        let cache = NSCache<NSString, NSRegularExpression>()
        cache.countLimit = 400
        self.cache = cache
    }

    nonisolated func regex(for pattern: String) -> NSRegularExpression? {
        regex(for: pattern, options: [])
    }

    nonisolated func regex(for pattern: String, options: NSRegularExpression.Options) -> NSRegularExpression? {
        let key = "\(options.rawValue)|\(pattern)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }

        cache.setObject(regex, forKey: key)
        return regex
    }

    nonisolated func clearCache() {
        cache.removeAllObjects()
    }
}

// MARK: - Rule Evaluation Context

/// Captures clipboard item fields once per rule pass so each condition does not
/// repeatedly traverse observable properties or rebuild NSString ranges.
fileprivate struct RuleEvaluationContext {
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

    fileprivate func evaluate(context: RuleEvaluationContext) -> Bool {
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
                return String(format: NSLocalizedString("%d 小时后自动删除", comment: "Rule action display: auto delete in hours"), minutes / 60)
            }
            return String(format: NSLocalizedString("%d 分钟后自动删除", comment: "Rule action display: auto delete in minutes"), minutes)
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

    fileprivate func evaluate(context: RuleEvaluationContext) -> Bool {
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

// MARK: - Deck Rule File (.deckrule)

/// .deckrule file format, used to import/export/share rules
nonisolated struct DeckRuleFile: Codable {
    static let fileExtension = "deckrule"
    static let mimeType = "application/x-deckrule"
    static let urlScheme = "deck"

    let version: Int
    let rules: [SmartRule]
    let metadata: Metadata

    struct Metadata: Codable {
        let name: String
        let description: String?
        let author: String?
        let createdAt: Date
        let tags: [String]?
    }

    init(rules: [SmartRule], name: String, description: String? = nil, author: String? = nil, tags: [String]? = nil) {
        self.version = 1
        self.rules = rules
        self.metadata = Metadata(
            name: name,
            description: description,
            author: author,
            createdAt: Date(),
            tags: tags
        )
    }

    init(rule: SmartRule, description: String? = nil, author: String? = nil) {
        self.init(rules: [rule], name: rule.name, description: description, author: author)
    }

    func export() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    static func `import`(from data: Data) throws -> DeckRuleFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(DeckRuleFile.self, from: data)
    }

    static func `import`(from url: URL) throws -> DeckRuleFile {
        let data = try Data(contentsOf: url)
        return try `import`(from: data)
    }

    /// Builds the share URL (deck://install-rule?payload=...)
    func generateShareURL() -> URL? {
        guard let data = try? export() else {
            return nil
        }
        let payload = Self.base64URLEncode(data)
        return URL(string: "\(Self.urlScheme)://install-rule?payload=\(payload)")
    }

    static func parse(from url: URL) -> DeckRuleFile? {
        guard url.scheme == urlScheme,
              url.host == "install-rule",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let payload = components.queryItems?.first(where: { $0.name == "payload" })?.value,
              let data = base64URLDecode(payload) else {
            return nil
        }
        return try? `import`(from: data)
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecode(_ string: String) -> Data? {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padding = 4 - (base64.count % 4)
        if padding < 4 {
            base64 += String(repeating: "=", count: padding)
        }
        return Data(base64Encoded: base64)
    }
}

// MARK: - Smart Rule Service

private struct CompiledSmartRule {
    let rule: SmartRule
    let hasIgnoreAction: Bool
    let hasRegexCondition: Bool

    init(rule: SmartRule) {
        self.rule = rule
        self.hasIgnoreAction = rule.actions.contains { action in
            if case .ignore = action { return true }
            return false
        }
        self.hasRegexCondition = rule.conditions.contains { condition in
            if case .contentMatches = condition { return true }
            return false
        }
    }
}

private struct RuleEvaluationSnapshot {
    let rules: [CompiledSmartRule]
    let containsIgnoreAction: Bool
    let containsRegexCondition: Bool
}

@Observable
final class SmartRuleService {
    static let shared = SmartRuleService()
    
    private(set) var rules: [SmartRule] = []
    private let autoDeleteScheduler = AutoDeleteScheduler()
    @ObservationIgnored private let evaluationCacheLock = NSLock()
    @ObservationIgnored private var enabledRuleEvaluationCache: [CompiledSmartRule] = []
    @ObservationIgnored private var enabledRulesContainIgnoreAction = false
    @ObservationIgnored private var enabledRulesContainRegexCondition = false
    
    private let rulesKey = "SmartRules"
    
    private init() {
        loadRules()
        setupDefaultRules()
        rebuildRuleEvaluationCache()
    }
    
    // MARK: - Rule Management

    private func rebuildRuleEvaluationCache() {
        let compiledRules = rules.compactMap { rule -> CompiledSmartRule? in
            guard rule.isEnabled, !rule.conditions.isEmpty else { return nil }
            return CompiledSmartRule(rule: rule)
        }
        evaluationCacheLock.lock()
        enabledRuleEvaluationCache = compiledRules
        enabledRulesContainIgnoreAction = compiledRules.contains { $0.hasIgnoreAction }
        enabledRulesContainRegexCondition = compiledRules.contains { $0.hasRegexCondition }
        evaluationCacheLock.unlock()
    }

    private func ruleEvaluationSnapshot() -> RuleEvaluationSnapshot {
        evaluationCacheLock.lock()
        let snapshot = RuleEvaluationSnapshot(
            rules: enabledRuleEvaluationCache,
            containsIgnoreAction: enabledRulesContainIgnoreAction,
            containsRegexCondition: enabledRulesContainRegexCondition
        )
        evaluationCacheLock.unlock()
        return snapshot
    }

    func rule(id: UUID) -> SmartRule? {
        rules.first { $0.id == id }
    }

    func listRules(query: String? = nil, limit: Int = 30) -> [SmartRule] {
        let trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let filteredRules: [SmartRule]
        if trimmedQuery.isEmpty {
            filteredRules = rules
        } else {
            filteredRules = rules.filter { rule in
                rule.name.localizedCaseInsensitiveContains(trimmedQuery)
            }
        }
        return Array(filteredRules.prefix(max(1, limit)))
    }
    
    func addRule(_ rule: SmartRule) {
        rules.append(rule)
        rebuildRuleEvaluationCache()
        saveRules()
    }
    
    @discardableResult
    func updateRule(_ rule: SmartRule) -> SmartRule? {
        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
            var updatedRule = rule
            updatedRule.id = rules[index].id
            updatedRule.createdAt = rules[index].createdAt
            updatedRule.updatedAt = Date()
            rules[index] = updatedRule
            rebuildRuleEvaluationCache()
            saveRules()
            return updatedRule
        }
        return nil
    }
    
    @discardableResult
    func deleteRule(id: UUID) -> SmartRule? {
        guard let index = rules.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let removedRule = rules.remove(at: index)
        rebuildRuleEvaluationCache()
        saveRules()
        return removedRule
    }
    
    func toggleRule(id: UUID) {
        if let index = rules.firstIndex(where: { $0.id == id }) {
            rules[index].isEnabled.toggle()
            rebuildRuleEvaluationCache()
            saveRules()
        }
    }
    
    func moveRule(from source: IndexSet, to destination: Int) {
        rules.move(fromOffsets: source, toOffset: destination)
        rebuildRuleEvaluationCache()
        saveRules()
    }

    func buildRule(from draft: AISmartRuleDraft) throws -> SmartRule {
        let trimmedName = draft.ruleName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw AISmartRuleDraftError.emptyRuleName
        }
        guard !draft.conditions.isEmpty else {
            throw AISmartRuleDraftError.missingConditions
        }
        guard !draft.actions.isEmpty else {
            throw AISmartRuleDraftError.missingActions
        }

        let conditions = try draft.conditions.map(resolveCondition)
        let actions = try draft.actions.map(resolveAction)

        return SmartRule(
            name: trimmedName,
            isEnabled: draft.isEnabled,
            conditions: conditions,
            conditionLogic: draft.conditionLogic,
            actions: actions
        )
    }

    @discardableResult
    func addAIGeneratedRule(from draft: AISmartRuleDraft) throws -> SmartRule {
        let rule = try buildRule(from: draft)
        addRule(rule)
        return rule
    }

    func makeApprovalPreview(for rule: SmartRule) -> AISmartRuleApprovalPreview {
        let conditionRows = rule.conditions.map { condition in
            AISmartRuleApprovalPreview.Row(
                icon: condition.iconName,
                title: condition.displayText,
                detail: nil
            )
        }

        let actionRows = rule.actions.map { action in
            AISmartRuleApprovalPreview.Row(
                icon: action.iconName,
                title: action.displayText,
                detail: action.aiPromptValue
            )
        }

        var warnings: [AISmartRuleApprovalPreview.Warning] = []

        let containsAIAutomation = rule.actions.contains { action in
            if case .aiPrompt = action { return true }
            return false
        }
        if containsAIAutomation {
            warnings.append(
                AISmartRuleApprovalPreview.Warning(
                    icon: "sparkles",
                    title: NSLocalizedString("包含 AI 自动化", comment: "AI smart rule preview warning title: AI automation"),
                    detail: NSLocalizedString("规则命中后不会再弹确认。AI 只能围绕触发当前规则的这一条内容执行，但它仍然可以写入新的剪贴板记录。", comment: "AI smart rule preview warning detail: AI automation")
                )
            )
        }

        let networkPluginRows = rule.actions.compactMap { action -> AISmartRuleApprovalPreview.Warning? in
            guard case .transform(let value) = action,
                  let pluginId = RuleAction.scriptPluginId(fromTransformValue: value),
                  let plugin = ScriptPluginService.shared.plugin(by: pluginId),
                  plugin.requiresNetwork else {
                return nil
            }

            let detail = plugin.isNetworkAuthorized
                ? NSLocalizedString("该脚本插件已经手动获得网络权限。规则触发时，当前这条内容可能被发送到外部网络服务。", comment: "AI smart rule preview warning detail: network plugin authorized")
                : NSLocalizedString("该脚本插件声明了网络权限，但默认不会自动放行。若你后续手动授权，它才会在规则触发时联网执行。", comment: "AI smart rule preview warning detail: network plugin declared")

            return AISmartRuleApprovalPreview.Warning(
                icon: "network",
                title: String(format: NSLocalizedString("包含联网脚本插件：%@", comment: "AI smart rule preview warning title: network plugin"), plugin.name),
                detail: detail
            )
        }
        warnings.append(contentsOf: networkPluginRows)

        return AISmartRuleApprovalPreview(
            ruleName: rule.name,
            isEnabled: rule.isEnabled,
            conditionLogicText: rule.conditionLogic == .all
                ? NSLocalizedString("满足全部条件时触发", comment: "AI smart rule preview condition logic: all")
                : NSLocalizedString("满足任一条件时触发", comment: "AI smart rule preview condition logic: any"),
            conditions: conditionRows,
            actions: actionRows,
            warnings: warnings,
            containsAIAutomation: containsAIAutomation,
            containsNetworkPlugin: !networkPluginRows.isEmpty
        )
    }
    
    // MARK: - Rule Evaluation
    
    /// Process an item through all rules. Returns actions to apply.
    func processItem(_ item: ClipboardItem) -> [RuleAction] {
        let snapshot = ruleEvaluationSnapshot()
        guard !snapshot.rules.isEmpty else { return [] }

        let context = RuleEvaluationContext(
            item: item,
            precomputeSearchTextRange: snapshot.containsRegexCondition
        )
        var actions: [RuleAction] = []
        actions.reserveCapacity(min(snapshot.rules.count * 2, 16))
        
        for compiledRule in snapshot.rules where compiledRule.rule.evaluate(context: context) {
            if compiledRule.hasIgnoreAction {
                log.debug("Rule '\(compiledRule.rule.name)' matched with ignore action; short-circuiting")
                return [.ignore]
            }
            actions.append(contentsOf: compiledRule.rule.actions)
            log.debug("Rule '\(compiledRule.rule.name)' matched for item")
        }
        
        return actions
    }
    
    func applyActions(_ actions: [RuleAction], to item: ClipboardItem) {
        guard !actions.isEmpty else { return }
        if actions.contains(where: { if case .ignore = $0 { return true }; return false }) {
            return
        }
        for action in actions {
            switch action {
            case .addTag(let tagName):
                if let tag = ensureTagExists(name: tagName),
                   let itemId = item.id {
                    Task {
                        await DeckDataStore.shared.updateItemTagById(id: itemId, tagId: tag.id)
                    }
                }
                
            case .markSensitive:
                if let itemId = item.id {
                    Task {
                        await DeckDataStore.shared.updateItemTagById(id: itemId, tagId: 999)
                    }
                }
                
            case .autoDelete(let minutes):
                if item.tagId != -1 {
                    log.debug("Auto-delete skipped for tagged item: id=\(item.id ?? -1), tagId=\(item.tagId)")
                    break
                }
                if let id = item.id {
                    scheduleAutoDeletion(itemId: id, minutes: minutes)
                } else {
                    log.warn("Auto-delete skipped: item id is missing")
                }
                
            case .transform(let typeName):
                // Transformations are applied before persisting the item to ensure data matches UI.
                log.debug("Transform '\(typeName)' already applied before saving")

            case .aiPrompt(let prompt):
                let normalizedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !normalizedPrompt.isEmpty else {
                    log.warn("Smart Rule AI action skipped: prompt is empty")
                    break
                }
                guard let itemId = item.id else {
                    log.warn("Smart Rule AI action skipped: item id is missing")
                    break
                }

                let sourceSnapshot = AIService.SmartRuleSourceSnapshot(
                    itemID: itemId,
                    uniqueID: item.uniqueId,
                    type: item.itemType.rawValue,
                    appName: item.appName,
                    content: item.searchText,
                    timestamp: item.timestamp
                )

                Task { @MainActor in
                    let result = await AIService.shared.runSmartRuleAutomation(
                        prompt: normalizedPrompt,
                        source: sourceSnapshot
                    )
                    if result.success {
                        await log.info("Smart Rule AI 执行成功: item_id=\(itemId), tool_calls=\(result.toolCalls.count)")
                    } else {
                        let errorText = result.errorMessage ?? "未知错误"
                        await log.warn("Smart Rule AI 执行失败: item_id=\(itemId), error=\(errorText)")
                    }
                }
                
            case .ignore:
                break
            }
        }
    }
    
    func shouldIgnoreItem(_ item: ClipboardItem) -> Bool {
        let snapshot = ruleEvaluationSnapshot()
        guard snapshot.containsIgnoreAction else { return false }

        let context = RuleEvaluationContext(
            item: item,
            precomputeSearchTextRange: snapshot.containsRegexCondition
        )
        return snapshot.rules.contains { compiledRule in
            compiledRule.hasIgnoreAction && compiledRule.rule.evaluate(context: context)
        }
    }

    private func ensureTagExists(name: String) -> DeckTag? {
        var tags = DeckUserDefaults.userTags
        if let existing = tags.first(where: { $0.name == name }) {
            return existing
        }

        let maxId = (tags.map { $0.id }.max() ?? 4) + 1
        let colorIndex = max(0, (tags.count + 1) % DeckTag.colorPalette.count)
        let newTag = DeckTag(id: maxId, name: name, colorIndex: colorIndex, isSystem: false)
        tags.append(newTag)
        DeckUserDefaults.userTags = tags

        Task { @MainActor in
            DeckViewModel.shared.reloadTags()
        }

        return newTag
    }
    
    // MARK: - Auto Deletion
    
    private func scheduleAutoDeletion(itemId: Int64, minutes: Int) {
        guard itemId > 0 else { return }
        let clampedMinutes = max(minutes, 1)
        Task { await autoDeleteScheduler.schedule(itemId: itemId, minutes: clampedMinutes) }
        log.debug("Scheduled auto-deletion for item \(itemId) in \(clampedMinutes) minutes")
    }

    func cancelAutoDeletion(itemId: Int64) {
        Task {
            let cancelled = await autoDeleteScheduler.cancel(itemId: itemId)
            if cancelled {
                await log.debug("Cancelled auto-deletion for item \(itemId)")
            }
        }
    }
    
    private func loadRules() {
        guard let data = UserDefaults.standard.data(forKey: rulesKey),
              let decoded = try? JSONDecoder().decode([SmartRule].self, from: data) else {
            return
        }
        rules = decoded
    }
    
    private func saveRules() {
        guard let data = try? JSONEncoder().encode(rules) else { return }
        UserDefaults.standard.set(data, forKey: rulesKey)
    }
    
    // MARK: - Default Rules
    
    private func setupDefaultRules() {
        guard rules.isEmpty else { return }
        
        // Rule 1: Detect API Keys (disabled by default)
        var apiKeyRule = SmartRule(
            name: NSLocalizedString("检测 API Key", comment: "Default smart rule name: detect API key"),
            conditions: [
                .contentMatches("(?i)(sk-|api[_-]?key|secret[_-]?key|access[_-]?token)[a-zA-Z0-9]{10,}")
            ],
            actions: [
                .markSensitive,
                .autoDelete(60)  // 1 hour
            ]
        )
        apiKeyRule.isEnabled = false  // Disabled by default
        
        // Rule 2: Detect passwords (disabled by default)
        var passwordRule = SmartRule(
            name: NSLocalizedString("检测密码", comment: "Default smart rule name: detect password"),
            conditions: [
                .contentMatches("(?i)(password|passwd|pwd)[\\s:=]+\\S+")
            ],
            actions: [
                .markSensitive,
                .autoDelete(30)  // 30 minutes
            ]
        )
        passwordRule.isEnabled = false  // Disabled by default
        
        rules = [apiKeyRule, passwordRule]
        rebuildRuleEvaluationCache()
        saveRules()
    }

    // MARK: - Import / Export

    func exportRule(_ rule: SmartRule, author: String? = nil, description: String? = nil) throws -> Data {
        let file = DeckRuleFile(rule: rule, description: description, author: author)
        return try file.export()
    }

    func exportRules(_ rules: [SmartRule], name: String, author: String? = nil, description: String? = nil, tags: [String]? = nil) throws -> Data {
        let file = DeckRuleFile(rules: rules, name: name, description: description, author: author, tags: tags)
        return try file.export()
    }

    func importRules(from url: URL) throws -> [SmartRule] {
        let file = try DeckRuleFile.import(from: url)
        return file.rules
    }

    func importRules(from data: Data) throws -> [SmartRule] {
        let file = try DeckRuleFile.import(from: data)
        return file.rules
    }

    /// Adds imported rules (new UUIDs are generated to avoid conflicts)
    func addImportedRules(_ importedRules: [SmartRule]) {
        for var rule in importedRules {
            rule.id = UUID()
            rule.createdAt = Date()
            rules.append(rule)
        }
        rebuildRuleEvaluationCache()
        saveRules()
        log.info("Imported \(importedRules.count) rules")
    }

    func generateShareURL(for rule: SmartRule, author: String? = nil) -> URL? {
        let file = DeckRuleFile(rule: rule, author: author)
        return file.generateShareURL()
    }

    func parseShareURL(_ url: URL) -> [SmartRule]? {
        guard let file = DeckRuleFile.parse(from: url) else { return nil }
        return file.rules
    }

    private func resolveCondition(_ draft: AISmartRuleDraft.ConditionDraft) throws -> RuleCondition {
        switch draft.type {
        case "content_contains":
            guard let text = draft.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw AISmartRuleDraftError.emptyConditionValue(draft.type)
            }
            return .contentContains(text)
        case "content_matches":
            guard let text = draft.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw AISmartRuleDraftError.emptyConditionValue(draft.type)
            }
            return .contentMatches(text)
        case "content_type":
            guard let contentType = draft.contentType?.trimmingCharacters(in: .whitespacesAndNewlines), !contentType.isEmpty else {
                throw AISmartRuleDraftError.emptyConditionValue(draft.type)
            }
            let allowedTypes = Set(["text", "image", "file", "url", "code", "color"])
            guard allowedTypes.contains(contentType) else {
                throw AISmartRuleDraftError.invalidContentType(contentType)
            }
            return .contentType(contentType)
        case "source_app":
            guard let text = draft.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw AISmartRuleDraftError.emptyConditionValue(draft.type)
            }
            return .sourceApp(text)
        case "content_length":
            guard let compareOp = draft.compareOp, let length = draft.length, length >= 0 else {
                throw AISmartRuleDraftError.invalidLength(draft.length ?? -1)
            }
            return .contentLength(compareOp, length)
        case "has_custom_title":
            return .hasCustomTitle
        default:
            throw AISmartRuleDraftError.invalidConditionType(draft.type)
        }
    }

    private func resolveAction(_ draft: AISmartRuleDraft.ActionDraft) throws -> RuleAction {
        switch draft.type {
        case "add_tag":
            guard let value = draft.value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
                throw AISmartRuleDraftError.emptyTagName
            }
            return .addTag(value)
        case "mark_sensitive":
            return .markSensitive
        case "auto_delete":
            guard let minutes = draft.minutes, minutes >= 1 else {
                throw AISmartRuleDraftError.invalidAutoDeleteMinutes(draft.minutes ?? -1)
            }
            return .autoDelete(minutes)
        case "transform":
            let raw = draft.transform?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !raw.isEmpty else {
                throw AISmartRuleDraftError.invalidTransform(raw)
            }
            if let stable = TransformType.fromStableCode(raw) {
                return .transform(stable.stableCode)
            }
            if let legacy = TransformType(rawValue: raw) {
                return .transform(legacy.stableCode)
            }
            throw AISmartRuleDraftError.invalidTransform(raw)
        case "script_plugin":
            let pluginId = draft.pluginId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let plugin = ScriptPluginService.shared.plugin(by: pluginId) else {
                throw AISmartRuleDraftError.pluginNotFound(pluginId)
            }
            return .transform(RuleAction.scriptPluginTransformValue(pluginId: plugin.id))
        case "ai_prompt":
            let prompt = draft.prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !prompt.isEmpty else {
                throw AISmartRuleDraftError.emptyAIPrompt
            }
            return .aiPrompt(prompt)
        case "ignore":
            return .ignore
        default:
            throw AISmartRuleDraftError.invalidActionType(draft.type)
        }
    }
}

actor AutoDeleteScheduler {
    struct Entry {
        let deadline: Date
        let itemId: Int64
        let token: UUID
    }

    typealias NowProvider = @Sendable () -> Date
    typealias SleepHandler = @Sendable (UInt64) async throws -> Void
    typealias DeleteHandler = @Sendable (Int64) async -> Void

    private var entries: [Entry] = []
    private var activeTokenByItem: [Int64: UUID] = [:]
    private var timerTask: Task<Void, Never>?
    // Protect against stale timer tasks that were cancelled cooperatively but still
    // reached the actor later.
    private var scheduleGeneration: UInt64 = 0
    private let nowProvider: NowProvider
    private let sleepHandler: SleepHandler
    private let deleteHandler: DeleteHandler

    init(
        nowProvider: @escaping NowProvider = { Date() },
        sleepHandler: @escaping SleepHandler = { try await Task.sleep(nanoseconds: $0) },
        deleteHandler: @escaping DeleteHandler = { id in
            await DeckDataStore.shared.deleteItemById(id: id)
        }
    ) {
        self.nowProvider = nowProvider
        self.sleepHandler = sleepHandler
        self.deleteHandler = deleteHandler
    }

    func schedule(itemId: Int64, minutes: Int) {
        let clampedMinutes = max(minutes, 1)
        let token = UUID()
        activeTokenByItem[itemId] = token
        let deadline = nowProvider().addingTimeInterval(TimeInterval(clampedMinutes * 60))
        entries.append(Entry(deadline: deadline, itemId: itemId, token: token))
        rescheduleIfNeeded()
    }

    func cancel(itemId: Int64) -> Bool {
        let existed = activeTokenByItem.removeValue(forKey: itemId) != nil
        if existed {
            entries.removeAll { $0.itemId == itemId }
            rescheduleIfNeeded()
        }
        return existed
    }

    private func rescheduleIfNeeded() {
        timerTask?.cancel()
        timerTask = nil
        scheduleGeneration &+= 1
        let generation = scheduleGeneration
        entries.removeAll { activeTokenByItem[$0.itemId] != $0.token }

        guard !entries.isEmpty else { return }

        let now = nowProvider()
        if entries.contains(where: { $0.deadline <= now }) {
            timerTask = Task(priority: .utility) { [weak self] in
                guard let self, !Task.isCancelled else { return }
                await self.fire(scheduledGeneration: generation)
            }
            return
        }

        guard let next = entries.min(by: { $0.deadline < $1.deadline }) else { return }
        let delay = max(0, next.deadline.timeIntervalSinceNow)
        let maxSeconds = Double(UInt64.max) / 1_000_000_000.0
        let clampedSeconds = min(delay, maxSeconds)
        let sleepNanos = UInt64(clampedSeconds * 1_000_000_000)

        timerTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                try await self.sleepHandler(sleepNanos)
                try Task.checkCancellation()
            } catch is CancellationError {
                return
            } catch {
                return
            }

            await self.fire(scheduledGeneration: generation)
        }
    }

    private func fire(scheduledGeneration: UInt64) async {
        guard scheduledGeneration == scheduleGeneration else { return }
        timerTask = nil

        let now = nowProvider()
        var dueIds: [Int64] = []

        for entry in entries where entry.deadline <= now {
            if activeTokenByItem[entry.itemId] == entry.token {
                dueIds.append(entry.itemId)
                activeTokenByItem.removeValue(forKey: entry.itemId)
            }
        }

        entries.removeAll { $0.deadline <= now || activeTokenByItem[$0.itemId] != $0.token }

        for id in dueIds {
            await deleteHandler(id)
            await MainActor.run {
                log.info("Auto-deleted item \(id)")
            }
        }

        rescheduleIfNeeded()
    }
}
