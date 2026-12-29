// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Smart rules for automatic clipboard processing

import Foundation
import SwiftUI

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

    func hasPendingAutoDeletes() async -> Bool {
        await autoDeleteScheduler.hasPending
    }

    var hasPendingAutoDeletesSync: Bool {
        autoDeleteScheduler.hasPendingSync
    }
    @ObservationIgnored private let evaluationCacheLock = NSLock()
    @ObservationIgnored private var enabledRuleEvaluationCache: [CompiledSmartRule] = []
    @ObservationIgnored private var enabledRulesContainIgnoreAction = false
    @ObservationIgnored private var enabledRulesContainRegexCondition = false
    #if DEBUG
    @ObservationIgnored private var _debugSuspendRuleEvaluation = false

    /// In-memory test override that suspends Smart Rule evaluation without modifying `UserDefaults.standard`.
    var debugSuspendRuleEvaluation: Bool {
        get {
            evaluationCacheLock.lock()
            defer { evaluationCacheLock.unlock() }
            return _debugSuspendRuleEvaluation
        }
        set {
            evaluationCacheLock.lock()
            _debugSuspendRuleEvaluation = newValue
            evaluationCacheLock.unlock()
        }
    }
    #endif
    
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
        #if DEBUG
        if _debugSuspendRuleEvaluation {
            evaluationCacheLock.unlock()
            return RuleEvaluationSnapshot(rules: [], containsIgnoreAction: false, containsRegexCondition: false)
        }
        #endif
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

        let plugins = rule.actions.compactMap { action -> ScriptPlugin? in
            guard case .transform(let value) = action,
                  let pluginId = RuleAction.scriptPluginId(fromTransformValue: value) else { return nil }
            return ScriptPluginService.shared.plugin(by: pluginId)
        }
        for plugin in plugins where plugin.requiresNetwork {
            let detail = plugin.isNetworkAuthorized
                ? NSLocalizedString("该脚本插件已经手动获得网络权限。规则触发时，当前这条内容可能被发送到外部网络服务。", comment: "AI smart rule preview warning detail: network plugin authorized")
                : NSLocalizedString("该脚本插件声明了网络权限，但默认不会自动放行。若你后续手动授权，它才会在规则触发时联网执行。", comment: "AI smart rule preview warning detail: network plugin declared")

            warnings.append(AISmartRuleApprovalPreview.Warning(
                icon: "network",
                title: String(format: NSLocalizedString("包含联网脚本插件：%@", comment: "AI smart rule preview warning title: network plugin"), plugin.name),
                detail: detail
            ))
        }
        for plugin in plugins {
            guard let status = plugin.clipboardWriteStatus else { continue }
            warnings.append(AISmartRuleApprovalPreview.Warning(
                icon: "clipboard",
                title: "\(plugin.name) · \(status)",
                detail: NSLocalizedString("允许后，规则匹配时插件可以替换你刚复制的文字。你可以在「脚本插件」设置中更改权限。", comment: "Smart rule approval: clipboard write permission")
            ))
        }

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
            containsNetworkPlugin: plugins.contains(where: \.requiresNetwork)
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
        let isSensitiveItem = item.tagId == 999
            || actions.contains(where: { if case .markSensitive = $0 { return true }; return false })
        let hasAutoDeleteAction = actions.contains(where: { if case .autoDelete = $0 { return true }; return false })
        for action in actions {
            switch action {
            case .addTag(let tagName):
                if !isSensitiveItem,
                   let tag = ensureTagExists(name: tagName),
                   let itemId = item.id {
                    UnfinishedWork.begin()
                    Task {
                        defer { UnfinishedWork.end() }
                        await DeckDataStore.shared.updateItemTagById(id: itemId, tagId: tag.id)
                    }
                }
                
            case .markSensitive:
                if let itemId = item.id {
                    UnfinishedWork.begin()
                    Task {
                        defer { UnfinishedWork.end() }
                        // Preserve rule-scheduled auto-deletion when the same rule also marks the item sensitive.
                        await DeckDataStore.shared.updateItemTagById(
                            id: itemId,
                            tagId: 999,
                            cancelAutoDeletion: !hasAutoDeleteAction
                        )
                    }
                }
                
            case .autoDelete(let minutes):
                if item.tagId != -1 && item.tagId != 999 {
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
                if isSensitiveItem {
                    log.warn("Smart Rule AI action skipped for sensitive item: item_id=\(item.id ?? -1)")
                    break
                }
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

                UnfinishedWork.begin()
                Task { @MainActor in
                    defer { UnfinishedWork.end() }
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

    /// The tag of this name, whatever its case, made if there is none.
    func tag(named name: String) -> DeckTag? {
        DeckTag.assignableTags.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } ?? ensureTagExists(name: name)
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
        UnfinishedWork.begin()
        Task {
            defer { UnfinishedWork.end() }
            await autoDeleteScheduler.schedule(itemId: itemId, minutes: clampedMinutes)
        }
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

    /// Builds a detailed human-readable summary of imported rules (conditions, actions, AI prompts,
    /// and outbound/network warnings) so users can review everything before importing (D11).
    func importConfirmationDetails(for importedRules: [SmartRule]) -> (message: String, hasHighRiskAction: Bool) {
        var blocks: [String] = []
        var hasHighRisk = false

        for rule in importedRules {
            let preview = makeApprovalPreview(for: rule)
            if !preview.warnings.isEmpty {
                hasHighRisk = true
            }
            var lines: [String] = ["• \(rule.name)"]
            if !preview.conditions.isEmpty {
                let condText = preview.conditions.map(\.title).joined(separator: "; ")
                lines.append("  \(NSLocalizedString("条件", comment: "AI approval: conditions of a smart rule")): \(condText)")
            }
            if !preview.actions.isEmpty {
                let actionText = preview.actions.map { row -> String in
                    if let detail = row.detail, !detail.isEmpty {
                        let snippet = detail.count > 160 ? String(detail.prefix(160)) + "…" : detail
                        return "\(row.title) (\(snippet))"
                    }
                    return row.title
                }.joined(separator: "; ")
                lines.append("  \(NSLocalizedString("动作", comment: "AI approval: actions of a smart rule")): \(actionText)")
            }
            for warning in preview.warnings {
                lines.append("  ⚠ \(warning.title)")
            }
            blocks.append(lines.joined(separator: "\n"))
        }

        let disabledNotice = NSLocalizedString(
            "为保障安全，导入的规则将默认处于关闭状态。你可以在“智能规则”设置中检查后再启用。",
            comment: "Smart rule import safety note: imported rules start disabled"
        )
        return (blocks.joined(separator: "\n\n") + "\n\n" + disabledNotice, hasHighRisk)
    }

    /// Adds imported rules (new UUIDs are generated to avoid conflicts; always disabled by default for safety, D11).
    func addImportedRules(_ importedRules: [SmartRule]) {
        for var rule in importedRules {
            rule.id = UUID()
            rule.isEnabled = false
            rule.createdAt = Date()
            rules.append(rule)
        }
        rebuildRuleEvaluationCache()
        saveRules()
        log.info("Imported \(importedRules.count) rules (disabled by default)")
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
