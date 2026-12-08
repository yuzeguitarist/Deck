// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

// MARK: - Rule editor

/// Editing a rule as a page of its own: name, conditions and actions in place, no stacked sheets.
struct SmartRuleEditorPage: View {
    let ruleID: UUID?
    @State private var ruleService = SmartRuleService.shared
    @State private var name = ""
    @State private var logic: SmartRule.ConditionLogic = .all
    @State private var conditions: [ConditionDraft] = []
    @State private var actions: [ActionDraft] = []
    @State private var loaded = false

    private var existingRule: SmartRule? {
        ruleID.flatMap { id in ruleService.rules.first { $0.id == id } }
    }

    var body: some View {
        SettingsPage {
            SettingsSubpageHeader(
                title: existingRule == nil ? NSLocalizedString("添加规则", comment: "Add rule") : NSLocalizedString("编辑规则", comment: "Edit rule")
            ) {
                Button(NSLocalizedString("取消", comment: "Cancel")) {
                    SettingsNavigationState.shared.goBack()
                }
                .buttonStyle(SettingsButtonStyle())
                Button(NSLocalizedString("保存", comment: "Save")) {
                    save()
                }
                .buttonStyle(SettingsButtonStyle(role: .primary))
                .disabled(!canSave)
            }

            SettingsSection(NSLocalizedString("规则名称", comment: "Rule name")) {
                SettingsTextField(placeholder: NSLocalizedString("例如：检测 API Key", comment: "Example: Detect API Key"), text: $name)
                    .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                    .padding(.vertical, 10)
            }

            SettingsSection(NSLocalizedString("条件", comment: "Conditions")) {
                ForEach($conditions) { $condition in
                    ConditionEditorRow(condition: $condition) {
                        conditions.removeAll { $0.id == condition.id }
                    }
                }
                Button {
                    conditions.append(ConditionDraft())
                } label: {
                    SettingsAddRowLabel(title: NSLocalizedString("添加条件", comment: "Add condition"))
                }
                .buttonStyle(.plain)
            } accessory: {
                SettingsMenuPicker(selection: $logic, options: [
                    (.all, NSLocalizedString("全部满足", comment: "All conditions")),
                    (.any, NSLocalizedString("任一满足", comment: "Any condition"))
                ])
            }

            SettingsSection(NSLocalizedString("动作", comment: "Actions")) {
                ForEach($actions) { $action in
                    ActionEditorRow(action: $action) {
                        actions.removeAll { $0.id == action.id }
                    }
                }
                Button {
                    actions.append(ActionDraft())
                } label: {
                    SettingsAddRowLabel(title: NSLocalizedString("添加动作", comment: "Add action"))
                }
                .buttonStyle(.plain)
            }

            if actions.contains(where: { $0.kind == .ai }) {
                SettingsBanner(
                    .warning,
                    title: NSLocalizedString("警告：将启用 AI 自动化高权限模式", comment: "Smart rule AI warning title"),
                    message: NSLocalizedString("开启后，AI 将不再弹出确认，可直接调用内部工具。", comment: "Smart rule AI warning detail 1")
                        + "\n"
                        + NSLocalizedString("权限限制：只能处理触发该规则的这一条记录；不能操作其他记录；不能创建、修改或删除脚本插件。", comment: "Smart rule AI warning detail 2")
                )
            }
        }
        .onAppear(perform: load)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !conditions.isEmpty && conditions.allSatisfy { $0.condition != nil }
            && !actions.isEmpty && actions.allSatisfy { $0.action != nil }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let rule = existingRule {
            name = rule.name
            logic = rule.conditionLogic
            conditions = rule.conditions.map(ConditionDraft.init)
            actions = rule.actions.map(ActionDraft.init)
        } else {
            conditions = [ConditionDraft()]
            actions = [ActionDraft()]
        }
    }

    private func save() {
        let ruleConditions = conditions.compactMap(\.condition)
        let ruleActions = actions.compactMap(\.action)
        var rule = existingRule ?? SmartRule(name: name, conditions: ruleConditions, actions: ruleActions)
        rule.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        rule.conditions = ruleConditions
        rule.conditionLogic = logic
        rule.actions = ruleActions
        if existingRule == nil {
            ruleService.addRule(rule)
        } else {
            _ = ruleService.updateRule(rule)
        }
        SettingsNavigationState.shared.goBack()
    }
}

// MARK: - Condition drafts

private struct ConditionDraft: Identifiable {
    enum Kind: Hashable, CaseIterable {
        case contains, regex, type, app, customTitle, length

        var title: String {
            switch self {
            case .contains: return NSLocalizedString("内容包含", comment: "Content contains")
            case .regex: return NSLocalizedString("内容匹配正则", comment: "Content matches regex")
            case .type: return NSLocalizedString("内容类型", comment: "Content type")
            case .app: return NSLocalizedString("来源应用", comment: "Source application")
            case .customTitle: return NSLocalizedString("拥有自定义标题", comment: "Has Custom Title")
            case .length: return NSLocalizedString("内容长度", comment: "Content length")
            }
        }
    }

    let id = UUID()
    var kind: Kind = .contains
    var text = ""
    var contentType = "text"
    var op: RuleCondition.CompareOp = .greaterThan
    var length = 1000

    init() {}

    init(_ condition: RuleCondition) {
        switch condition {
        case .contentContains(let value): kind = .contains; text = value
        case .contentMatches(let value): kind = .regex; text = value
        case .contentType(let value): kind = .type; contentType = value
        case .sourceApp(let value): kind = .app; text = value
        case .hasCustomTitle: kind = .customTitle
        case .contentLength(let compare, let value): kind = .length; op = compare; length = value
        }
    }

    var condition: RuleCondition? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .contains: return trimmed.isEmpty ? nil : .contentContains(text)
        case .regex: return trimmed.isEmpty ? nil : .contentMatches(text)
        case .type: return .contentType(contentType)
        case .app: return trimmed.isEmpty ? nil : .sourceApp(trimmed)
        case .customTitle: return .hasCustomTitle
        case .length: return .contentLength(op, max(0, length))
        }
    }
}

private enum RuleContentTypes {
    static let all: [(String, String)] = [
        ("text", NSLocalizedString("文本", comment: "Content type: text")),
        ("image", NSLocalizedString("图片", comment: "Content type: image")),
        ("file", NSLocalizedString("文件", comment: "Content type: file")),
        ("url", NSLocalizedString("链接", comment: "Content type: url")),
        ("code", NSLocalizedString("代码", comment: "Content type: code")),
        ("color", NSLocalizedString("颜色", comment: "Content type: color"))
    ]
}

private struct ConditionEditorRow: View {
    @Binding var condition: ConditionDraft
    let onRemove: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                SettingsMenuPicker(
                    selection: $condition.kind,
                    items: ConditionDraft.Kind.allCases.map { SettingsMenuOption($0, $0.title) },
                    style: .field(minimumWidth: 150)
                )
                .fixedSize()

                value

                SettingsIconButton(systemName: "minus.circle", help: NSLocalizedString("删除", comment: "Delete")) {
                    onRemove()
                }
            }
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.vertical, 9)
            SettingsDivider()
        }
    }

    @ViewBuilder
    private var value: some View {
        switch condition.kind {
        case .contains:
            SettingsTextField(placeholder: NSLocalizedString("输入要包含的文本", comment: "Enter text to contain"), text: $condition.text)
        case .regex:
            SettingsTextField(placeholder: NSLocalizedString("输入正则表达式", comment: "Enter regular expression"), text: $condition.text, monospaced: true)
        case .app:
            SettingsTextField(placeholder: NSLocalizedString("输入应用名称", comment: "Enter application name"), text: $condition.text)
        case .type:
            SettingsMenuPicker(selection: $condition.contentType, options: RuleContentTypes.all)
            Spacer(minLength: 0)
        case .customTitle:
            Spacer(minLength: 0)
        case .length:
            SettingsMenuPicker(selection: $condition.op, options: [
                (.greaterThan, NSLocalizedString("大于", comment: "Greater than")),
                (.lessThan, NSLocalizedString("小于", comment: "Less than")),
                (.equals, NSLocalizedString("等于", comment: "Equals"))
            ])
            SettingsNumberField(value: $condition.length)
                .frame(width: 72)
            Text(NSLocalizedString("字符", comment: "Characters"))
                .font(.system(size: SettingsMetrics.titleFontSize))
                .foregroundStyle(SettingsColors.textSecondary)
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Action drafts

private struct ActionDraft: Identifiable {
    enum Kind: Hashable {
        case tag, sensitive, autoDelete, ignore, transform, plugin, ai
    }

    let id = UUID()
    var kind: Kind = .tag
    var text = ""
    var minutes = 60
    var transform: TransformType = .jsonFormat
    var pluginID = ""

    init() {}

    init(_ action: RuleAction) {
        switch action {
        case .addTag(let value): kind = .tag; text = value
        case .markSensitive: kind = .sensitive
        case .autoDelete(let value): kind = .autoDelete; minutes = value
        case .ignore: kind = .ignore
        case .aiPrompt(let value): kind = .ai; text = value
        case .transform(let value):
            if let plugin = RuleAction.scriptPluginId(fromTransformValue: value) {
                kind = .plugin
                pluginID = plugin
            } else {
                kind = .transform
                transform = TransformType.fromStableCode(value) ?? TransformType(rawValue: value) ?? .jsonFormat
            }
        }
    }

    var action: RuleAction? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .tag: return trimmed.isEmpty ? nil : .addTag(trimmed)
        case .sensitive: return .markSensitive
        case .autoDelete: return .autoDelete(min(max(minutes, 1), 1440))
        case .ignore: return .ignore
        case .transform: return .transform(transform.stableCode)
        case .plugin: return pluginID.isEmpty ? nil : .transform(RuleAction.scriptPluginTransformValue(pluginId: pluginID))
        case .ai: return trimmed.isEmpty ? nil : .aiPrompt(trimmed)
        }
    }

    /// The value the type menu shows: a transform and a plugin are one choice each.
    var choice: ActionChoice {
        switch kind {
        case .transform: return .transform(transform)
        case .plugin: return .plugin(pluginID)
        default: return .kind(kind)
        }
    }

    mutating func apply(_ choice: ActionChoice) {
        switch choice {
        case .kind(let kind): self.kind = kind
        case .transform(let type): kind = .transform; transform = type
        case .plugin(let id): kind = .plugin; pluginID = id
        }
    }
}

private enum ActionChoice: Hashable {
    case kind(ActionDraft.Kind)
    case transform(TransformType)
    case plugin(String)
}

private struct ActionEditorRow: View {
    @Binding var action: ActionDraft
    let onRemove: () -> Void
    @State private var pluginService = ScriptPluginService.shared

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    SettingsMenuPicker(
                        selection: Binding(get: { action.choice }, set: { action.apply($0) }),
                        items: choices,
                        style: .field(minimumWidth: 150)
                    )
                    .fixedSize()

                    value

                    SettingsIconButton(systemName: "minus.circle", help: NSLocalizedString("删除", comment: "Delete")) {
                        onRemove()
                    }
                }

                if action.kind == .ai {
                    SettingsPromptEditor(
                        placeholder: NSLocalizedString("提示词（Prompt）为必填项", comment: "Smart rule AI action: prompt required"),
                        text: $action.text
                    )
                }
            }
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.vertical, 9)
            SettingsDivider()
        }
    }

    @ViewBuilder
    private var value: some View {
        switch action.kind {
        case .tag:
            SettingsTextField(placeholder: NSLocalizedString("输入标签名称", comment: "Enter tag name"), text: $action.text)
        case .autoDelete:
            SettingsMenuPicker(
                selection: $action.minutes,
                options: [1, 5, 10, 30, 60, 180, 720, 1440].map { ($0, String.localizedStringWithFormat(NSLocalizedString("%d 分钟后删除", comment: "Delete after minutes"), $0)) },
                unlistedSelectionTitle: String.localizedStringWithFormat(NSLocalizedString("%d 分钟后删除", comment: "Delete after minutes"), action.minutes)
            )
            Spacer(minLength: 0)
        default:
            Spacer(minLength: 0)
        }
    }

    private var choices: [SettingsMenuOption<ActionChoice>] {
        var options: [SettingsMenuOption<ActionChoice>] = [
            SettingsMenuOption(.kind(.tag), NSLocalizedString("添加标签", comment: "Add tag"), icon: .symbol("tag")),
            SettingsMenuOption(.kind(.sensitive), NSLocalizedString("标记敏感", comment: "Mark sensitive"), icon: .symbol("eye.slash")),
            SettingsMenuOption(.kind(.autoDelete), NSLocalizedString("自动删除", comment: "Auto delete"), icon: .symbol("timer")),
            SettingsMenuOption(.kind(.ignore), NSLocalizedString("不保存", comment: "Don't save"), icon: .symbol("nosign")),
            SettingsMenuOption(.kind(.ai), NSLocalizedString("AI 自动化", comment: "Smart rule action: AI automation"), icon: .symbol("sparkles"))
        ]
        for (index, type) in TransformType.allCases.enumerated() {
            options.append(SettingsMenuOption(
                .transform(type),
                NSLocalizedString(type.rawValue, comment: "Transform type display name"),
                icon: .symbol(type.icon),
                header: index == 0 ? NSLocalizedString("转换", comment: "Transform") : nil
            ))
        }
        let plugins = pluginService.plugins.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        for (index, plugin) in plugins.enumerated() {
            options.append(SettingsMenuOption(
                .plugin(plugin.id),
                plugin.name,
                icon: .symbol(plugin.displayIcon),
                header: index == 0 ? NSLocalizedString("脚本插件", comment: "Script plugins") : nil
            ))
        }
        return options
    }
}
