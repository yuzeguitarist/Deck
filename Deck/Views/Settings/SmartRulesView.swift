// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SmartRulesView: View {
    @State private var ruleService = SmartRuleService.shared
    @State private var showImportPicker = false
    @State private var showExportPicker = false
    @State private var exportingRule: SmartRule?
    @State private var importAlert: ImportAlertData?

    struct ImportAlertData: Identifiable {
        let id = UUID()
        let rules: [SmartRule]
        let fileName: String
    }

    var body: some View {
        SettingsPage {
            SettingsPageHeader(
                tab: .smartRules,
                subtitle: NSLocalizedString("添加规则来自动处理剪贴板内容", comment: "Add rules to automatically process clipboard content")
            )

            SettingsSection(
                NSLocalizedString("规则", comment: "Smart rules: list section"),
                footer: ruleService.rules.isEmpty ? nil : NSLocalizedString("规则按列表顺序依次执行。", comment: "Smart rules: rules run in list order")
            ) {
                if ruleService.rules.isEmpty {
                    SettingsEmptyRow(title: NSLocalizedString("没有智能规则", comment: "No smart rules"))
                    SettingsDivider()
                }

                ForEach(Array(ruleService.rules.enumerated()), id: \.element.id) { index, rule in
                    ruleRow(rule, index: index)
                }

                Button {
                    SettingsNavigationState.shared.push(.smartRule(nil))
                } label: {
                    SettingsAddRowLabel(title: NSLocalizedString("添加规则", comment: "Add rule"))
                }
                .buttonStyle(.plain)
            } accessory: {
                SettingsIconButton(systemName: "square.and.arrow.down", help: NSLocalizedString("导入规则", comment: "Import rules")) {
                    showImportPicker = true
                }
            }

            SettingsSection {
                SettingsLinkRow(
                    title: NSLocalizedString("使用指南", comment: "Smart rules: usage guide title"),
                    opensExternally: true,
                    showDivider: false
                ) {
                    NSWorkspace.shared.open(DeckSupportLinks.docs("automation/smart-rules"))
                }
            }
        }
        .fileImporter(
            isPresented: $showImportPicker,
            allowedContentTypes: [.deckRule, .json, .data],
            allowsMultipleSelection: true
        ) { result in
            handleImport(result)
        }
        .fileExporter(
            isPresented: $showExportPicker,
            document: exportingRule.map { DeckRuleDocument(rule: $0) },
            contentType: .deckRule,
            defaultFilename: "\(exportingRule?.name ?? "rule").deckrule"
        ) { result in
            if case .failure(let error) = result {
                log.error("Export failed: \(error)")
            }
            exportingRule = nil
        }
        .alert(item: $importAlert) { alertData in
            Alert(
                title: Text(NSLocalizedString("导入规则", comment: "Import rules")),
                message: Text(String(format: NSLocalizedString("确定要导入 %d 条规则吗？\n来源: %@", comment: "Confirm import rules"), alertData.rules.count, alertData.fileName)),
                primaryButton: .default(Text(NSLocalizedString("导入", comment: "Import"))) {
                    ruleService.addImportedRules(alertData.rules)
                },
                secondaryButton: .cancel(Text(NSLocalizedString("取消", comment: "Cancel")))
            )
        }
    }

    private func ruleRow(_ rule: SmartRule, index: Int) -> some View {
        SettingsItemRow(
            icon: SettingsItemIcon(source: .tile(symbol: rule.actions.contains { $0.aiPromptValue != nil } ? "sparkles" : "wand.and.stars", top: "B98BFF", bottom: "8B4CF0")),
            title: rule.name,
            subtitle: Self.summary(of: rule),
            isDimmed: !rule.isEnabled
        ) {
            HStack(spacing: 6) {
                SettingsSwitch(isOn: Binding(
                    get: { rule.isEnabled },
                    set: { _ in ruleService.toggleRule(id: rule.id) }
                ))
                .accessibilityLabel(rule.name)
                SettingsMoreButton {
                    menu(for: rule, index: index)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            SettingsNavigationState.shared.push(.smartRule(rule.id))
        }
    }

    private func menu(for rule: SmartRule, index: Int) -> [SettingsMenuEntry] {
        var entries: [SettingsMenuEntry] = [
            .item(NSLocalizedString("编辑", comment: "Edit"), icon: .symbol("pencil")) {
                SettingsNavigationState.shared.push(.smartRule(rule.id))
            },
            .item(NSLocalizedString("导出为文件", comment: "Smart rules: export to file"), icon: .symbol("square.and.arrow.up")) {
                exportingRule = rule
                showExportPicker = true
            },
            .item(NSLocalizedString("复制分享链接", comment: "Smart rules: copy share link"), icon: .symbol("link")) {
                if let url = ruleService.generateShareURL(for: rule) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                }
            }
        ]
        if ruleService.rules.count > 1 {
            entries.append(.separator)
            entries.append(.item(NSLocalizedString("上移", comment: "Move up"), icon: .symbol("arrow.up"), isEnabled: index > 0) {
                ruleService.moveRule(from: IndexSet(integer: index), to: index - 1)
            })
            entries.append(.item(NSLocalizedString("下移", comment: "Move down"), icon: .symbol("arrow.down"), isEnabled: index < ruleService.rules.count - 1) {
                ruleService.moveRule(from: IndexSet(integer: index), to: index + 2)
            })
        }
        entries.append(.separator)
        entries.append(.destructive(NSLocalizedString("删除", comment: "Delete"), icon: .symbol("trash")) {
            ruleService.deleteRule(id: rule.id)
        })
        return entries
    }

    static func summary(of rule: SmartRule) -> String {
        let conditions = rule.conditions.map(\.shortDisplayText).joined(separator: " + ")
        let actions = rule.actions.map(\.shortDisplayText).joined(separator: ", ")
        return conditions + " → " + actions
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            var allRules: [SmartRule] = []
            var fileNames: [String] = []

            for url in urls {
                guard url.startAccessingSecurityScopedResource() else {
                    log.error("Failed to access file: \(url)")
                    continue
                }
                defer { url.stopAccessingSecurityScopedResource() }

                do {
                    let rules = try ruleService.importRules(from: url)
                    allRules.append(contentsOf: rules)
                    fileNames.append(url.lastPathComponent)
                } catch {
                    log.error("Import failed for \(url.lastPathComponent): \(error)")
                }
            }

            if !allRules.isEmpty {
                let displayName = fileNames.count == 1 ? fileNames[0] : fileNames.joined(separator: ", ")
                importAlert = ImportAlertData(rules: allRules, fileName: displayName)
            }

        case .failure(let error):
            log.error("File picker error: \(error)")
        }
    }
}

extension UTType {
    nonisolated static let deckRule: UTType = {
        if let registered = UTType("com.jellyfish.deck.rule") {
            return registered
        }
        return UTType(exportedAs: "com.jellyfish.deck.rule", conformingTo: .json)
    }()
}

nonisolated struct DeckRuleDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.deckRule, .json] }

    let rule: SmartRule

    init(rule: SmartRule) {
        self.rule = rule
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let file = try DeckRuleFile.import(from: data)
        guard let firstRule = file.rules.first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.rule = firstRule
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let data = try DeckRuleFile(rule: rule).export()
        return FileWrapper(regularFileWithContents: data)
    }
}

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

/// The title of a page further in, with its actions on the right.
struct SettingsSubpageHeader<Actions: View>: View {
    let title: String
    let actions: Actions

    init(title: String, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(SettingsColors.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            actions
        }
        .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
        .padding(.top, 10)
    }
}

extension SettingsSubpageHeader where Actions == EmptyView {
    init(title: String) {
        self.init(title: title) { EmptyView() }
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
                options: [1, 5, 10, 30, 60, 180, 720, 1440].map { ($0, String(format: NSLocalizedString("%d 分钟后删除", comment: "Delete after minutes"), $0)) },
                unlistedSelectionTitle: String(format: NSLocalizedString("%d 分钟后删除", comment: "Delete after minutes"), action.minutes)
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

/// A few lines of text in a grey field.
struct SettingsPromptEditor: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: SettingsMetrics.titleFontSize))
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .frame(minHeight: 72, maxHeight: 140)
            .background {
                RoundedRectangle(cornerRadius: SettingsMetrics.controlRadius, style: .continuous)
                    .fill(SettingsColors.surfaceVariant)
            }
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.system(size: SettingsMetrics.titleFontSize))
                        .foregroundStyle(SettingsColors.textTertiary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }
    }
}
