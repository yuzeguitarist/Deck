// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import UniformTypeIdentifiers

struct SmartRulesView: View {
    @State private var ruleService = SmartRuleService.shared
    @State private var showAddRule = false
    @State private var editingRule: SmartRule?
    @State private var showImportPicker = false
    @State private var showExportPicker = false
    @State private var exportingRule: SmartRule?
    @State private var shareURL: URL?
    @State private var showShareSheet = false
    @State private var importAlert: ImportAlertData?

    struct ImportAlertData: Identifiable {
        let id = UUID()
        let rules: [SmartRule]
        let fileName: String
    }

    var body: some View {
        SettingsScrollPage {
            VStack(spacing: 16) {
                SettingsSectionHeader(title: NSLocalizedString("智能规则", comment: "Settings tab: Smart Rules")) {
                    HStack(spacing: 6) {
                        SettingsIconButton(systemName: "square.and.arrow.down", help: NSLocalizedString("导入规则", comment: "Import rules")) {
                            showImportPicker = true
                        }
                        SettingsIconButton(systemName: "plus", help: NSLocalizedString("添加规则", comment: "Add rule")) {
                            showAddRule = true
                        }
                    }
                }
                .padding(.bottom, -6)

                if ruleService.rules.isEmpty {
                    emptyState
                } else {
                    rulesList
                }

                usageGuide
            }
        }
        .sheet(isPresented: $showAddRule) {
            RuleEditorView(rule: nil) { newRule in
                ruleService.addRule(newRule)
            }
        }
        .sheet(item: $editingRule) { rule in
            RuleEditorView(rule: rule) { updatedRule in
                ruleService.updateRule(updatedRule)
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
                let displayName = fileNames.count == 1 ? fileNames[0] : "\(fileNames.count) 个文件"
                importAlert = ImportAlertData(rules: allRules, fileName: displayName)
            }

        case .failure(let error):
            log.error("File picker error: \(error)")
        }
    }

    private var emptyState: some View {
        SettingsCard {
            VStack(spacing: 16) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 40))
                    .foregroundStyle(SettingsColors.textTertiary)

                Text(NSLocalizedString("没有智能规则", comment: "No smart rules"))
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(SettingsColors.textSecondary)

                Text(NSLocalizedString("添加规则来自动处理剪贴板内容", comment: "Add rules to automatically process clipboard content"))
                    .font(.system(size: 13))
                    .foregroundStyle(SettingsColors.textTertiary)

                Button(NSLocalizedString("添加第一条规则", comment: "Add First Rule")) {
                    showAddRule = true
                }
                .buttonStyle(SettingsPrimaryButtonStyle())
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        }
    }

    private var rulesList: some View {
        SettingsCard {
            VStack(spacing: 0) {
                ForEach(Array(ruleService.rules.enumerated()), id: \.element.id) { index, rule in
                    RuleRow(rule: rule) {
                        ruleService.toggleRule(id: rule.id)
                    } onEdit: {
                        editingRule = rule
                    } onExport: {
                        exportingRule = rule
                        showExportPicker = true
                    } onShare: {
                        if let url = ruleService.generateShareURL(for: rule) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        }
                    } onDelete: {
                        ruleService.deleteRule(id: rule.id)
                    }

                    if index < ruleService.rules.count - 1 {
                        SettingsDivider()
                    }
                }
            }
        }
    }

    // MARK: - Usage Guide

    private var usageGuide: some View {
        SettingsSection(NSLocalizedString("使用指南", comment: "Smart rules: usage guide title")) {
            VStack(alignment: .leading, spacing: 0) {
                guideSection(
                    icon: "gearshape.2",
                    title: NSLocalizedString("工作原理", comment: "Smart rules guide: how it works"),
                    content: NSLocalizedString("每条规则由「条件」和「动作」组成。新内容进入剪贴板时，Deck 会按列表顺序逐条检查规则——当条件满足时，自动执行对应动作。", comment: "Smart rules guide: how it works description")
                )

                guideDivider

                guideSection(
                    icon: "checklist",
                    title: NSLocalizedString("可用条件", comment: "Smart rules guide: available conditions"),
                    content: NSLocalizedString("内容包含 · 正则匹配 · 内容类型（文本/图片/链接等）· 来源应用 · 内容长度 · 是否有自定义标题", comment: "Smart rules guide: conditions list")
                )

                guideDivider

                guideSection(
                    icon: "bolt.fill",
                    title: NSLocalizedString("可用动作", comment: "Smart rules guide: available actions"),
                    content: NSLocalizedString("添加标签 · 标记敏感 · 自动删除（定时）· 不保存到历史 · 文本转换（JSON 格式化、Base64 编解码、大小写转换等 18 种）", comment: "Smart rules guide: actions list")
                        + " · "
                        + NSLocalizedString("AI 自动化（Prompt 必填）", comment: "Smart rules guide: AI action in list")
                )

                VStack(alignment: .leading, spacing: 6) {
                    Text(NSLocalizedString("小贴士", comment: "Smart rules guide: tips title"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(SettingsColors.textSecondary)
                        .padding(.bottom, 2)

                    guideTip(NSLocalizedString("规则按列表顺序依次执行，可拖拽调整优先级。", comment: "Smart rules guide: tip order"))
                    guideTip(NSLocalizedString("支持导入/导出 .deckrule 文件，方便与他人共享。", comment: "Smart rules guide: tip export"))
                    guideTip(NSLocalizedString("首次使用会自动创建「检测 API Key」和「检测密码」两条预设规则，默认关闭。", comment: "Smart rules guide: tip presets"))
                    guideTip(NSLocalizedString("条件逻辑支持「全部满足」或「任一满足」两种模式。", comment: "Smart rules guide: tip logic"))
                }
                .padding(12)
                .background(SettingsColors.surfaceVariant)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .padding(.top, 14)
            }
            .padding(16)
        }
    }

    private var guideDivider: some View {
        Rectangle()
            .fill(SettingsColors.divider)
            .frame(height: 0.5)
            .padding(.vertical, 10)
    }

    private func guideSection(icon: String, title: String, content: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(SettingsColors.textSecondary)
                .frame(width: 16, height: 16)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)
                Text(content)
                    .font(.system(size: 11.5))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func guideTip(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Circle()
                .fill(SettingsColors.textTertiary)
                .frame(width: 4, height: 4)
                .padding(.top, 5)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(SettingsColors.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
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

// MARK: - Rule Row

private struct RuleRow: View {
    let rule: SmartRule
    let onToggle: () -> Void
    let onEdit: () -> Void
    let onExport: () -> Void
    let onShare: () -> Void
    let onDelete: () -> Void

    @State private var showCopiedTip = false
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: Binding(
                get: { rule.isEnabled },
                set: { _ in onToggle() }
            ))
            .toggleStyle(.switch)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 4) {
                Text(rule.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(rule.isEnabled ? SettingsColors.textPrimary : SettingsColors.textSecondary)

                HStack(spacing: 4) {
                    Text(truncatedConditions)
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsColors.textSecondary)
                        .lineLimit(1)

                    Text("→")
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsColors.textTertiary)

                    Text(truncatedActions)
                        .font(.system(size: 11))
                        .foregroundStyle(SettingsColors.textSecondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if isHovering {
                HStack(spacing: 8) {
                    Button { onEdit() } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsColors.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("编辑")

                    Button { onExport() } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsColors.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("导出为文件")

                    Button {
                        onShare()
                        showCopiedTip = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            showCopiedTip = false
                        }
                    } label: {
                        Image(systemName: "link")
                            .font(.system(size: 12))
                            .foregroundStyle(SettingsColors.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("复制分享链接")
                    .popover(isPresented: $showCopiedTip) {
                        Text("已复制分享链接")
                            .font(.caption)
                            .padding(8)
                    }

                    Button { onDelete() } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    .help("删除")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
        }
    }

    private var truncatedConditions: String {
        let texts = rule.conditions.map { $0.shortDisplayText }
        let joined = texts.joined(separator: " + ")
        if joined.count > 30 {
            return String(joined.prefix(27)) + "..."
        }
        return joined
    }

    private var truncatedActions: String {
        let texts = rule.actions.map { $0.shortDisplayText }
        let joined = texts.joined(separator: ", ")
        if joined.count > 20 {
            return String(joined.prefix(17)) + "..."
        }
        return joined
    }
}

// MARK: - Rule Editor

private struct RuleEditorView: View {
    @Environment(\.dismiss) private var dismiss

    let existingRule: SmartRule?
    let onSave: (SmartRule) -> Void

    @State private var name: String = ""
    @State private var conditions: [RuleCondition] = []
    @State private var conditionLogic: SmartRule.ConditionLogic = .all
    @State private var actions: [RuleAction] = []
    @State private var isEnabled: Bool = true

    @State private var showAddCondition = false
    @State private var showAddAction = false

    private var hasInvalidAIPrompt: Bool {
        actions.contains { action in
            guard let prompt = action.aiPromptValue else { return false }
            return prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private var canSaveRule: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !conditions.isEmpty
            && !actions.isEmpty
            && !hasInvalidAIPrompt
    }

    init(rule: SmartRule?, onSave: @escaping (SmartRule) -> Void) {
        self.existingRule = rule
        self.onSave = onSave

        if let rule = rule {
            _name = State(initialValue: rule.name)
            _conditions = State(initialValue: rule.conditions)
            _conditionLogic = State(initialValue: rule.conditionLogic)
            _actions = State(initialValue: rule.actions)
            _isEnabled = State(initialValue: rule.isEnabled)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("取消") {
                    dismiss()
                }
                .buttonStyle(.plain)
                .focusable(false)
                .foregroundStyle(SettingsColors.textSecondary)

                Spacer()

                Text(existingRule == nil ? NSLocalizedString("添加规则", comment: "Add rule") : NSLocalizedString("编辑规则", comment: "Edit rule"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)

                Spacer()

                Button(NSLocalizedString("保存", comment: "Save")) {
                    saveRule()
                }
                .buttonStyle(.plain)
                .focusable(false)
                .foregroundStyle(canSaveRule ? SettingsColors.accent : SettingsColors.textTertiary)
                .disabled(!canSaveRule)
            }
            .padding(16)

            Rectangle()
                .fill(SettingsColors.divider)
                .frame(height: 1)

            ScrollView {
                VStack(spacing: 16) {
                    SettingsCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(NSLocalizedString("规则名称", comment: "Rule name"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(SettingsColors.textSecondary)
                                .textCase(.uppercase)

                            SettingsTextField(placeholder: NSLocalizedString("例如：检测 API Key", comment: "Example: Detect API Key"), text: $name)
                                .frame(height: 20)
                                .padding(8)
                                .background(SettingsColors.surfaceVariant)
                                .cornerRadius(6)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    }

                    SettingsCard {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text(NSLocalizedString("条件", comment: "Conditions"))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(SettingsColors.textSecondary)
                                    .textCase(.uppercase)

                                Spacer()

                                HStack(spacing: 2) {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.15)) {
                                            conditionLogic = .all
                                        }
                                    } label: {
                                        Text(NSLocalizedString("全部满足", comment: "All conditions"))
                                            .font(.system(size: 11, weight: conditionLogic == .all ? .medium : .regular))
                                            .foregroundStyle(conditionLogic == .all ? SettingsColors.textPrimary : SettingsColors.textSecondary)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 4)
                                            .background(
                                                RoundedRectangle(cornerRadius: 5)
                                                    .fill(conditionLogic == .all ? SettingsColors.surface : Color.clear)
                                                    .shadow(color: conditionLogic == .all ? Color.black.opacity(0.06) : Color.clear, radius: 1, y: 1)
                                            )
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        withAnimation(.easeInOut(duration: 0.15)) {
                                            conditionLogic = .any
                                        }
                                    } label: {
                                        Text(NSLocalizedString("任一满足", comment: "Any condition"))
                                            .font(.system(size: 11, weight: conditionLogic == .any ? .medium : .regular))
                                            .foregroundStyle(conditionLogic == .any ? SettingsColors.textPrimary : SettingsColors.textSecondary)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 4)
                                            .background(
                                                RoundedRectangle(cornerRadius: 5)
                                                    .fill(conditionLogic == .any ? SettingsColors.surface : Color.clear)
                                                    .shadow(color: conditionLogic == .any ? Color.black.opacity(0.06) : Color.clear, radius: 1, y: 1)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(2)
                                .background(
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(SettingsColors.surfaceVariant)
                                )
                            }

                            ForEach(Array(conditions.enumerated()), id: \.offset) { index, condition in
                                HStack(spacing: 8) {
                                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                                        .font(.system(size: 15))
                                        .foregroundStyle(SettingsColors.accent.opacity(0.7))

                                    Text(condition.displayText)
                                        .font(.system(size: 12))
                                        .foregroundStyle(SettingsColors.textPrimary)
                                        .lineLimit(2)

                                    Spacer()

                                    Button {
                                        conditions.remove(at: index)
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                            .font(.system(size: 14))
                                            .foregroundStyle(SettingsColors.textTertiary)
                                    }
                                    .buttonStyle(.plain)
                                    .focusable(false)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(SettingsColors.surfaceVariant)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }

                            Button {
                                showAddCondition = true
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "plus.circle")
                                    Text(NSLocalizedString("添加条件", comment: "Add condition"))
                                }
                                .font(.system(size: 12))
                                .foregroundStyle(SettingsColors.accent)
                            }
                            .buttonStyle(.plain)
                            .focusable(false)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    }

                    SettingsCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(NSLocalizedString("动作", comment: "Actions"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(SettingsColors.textSecondary)
                                .textCase(.uppercase)

                            ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                                HStack(spacing: 8) {
                                    Image(systemName: "bolt.circle.fill")
                                        .font(.system(size: 15))
                                        .foregroundStyle(Color.green.opacity(0.7))

                                    Text(action.displayText)
                                        .font(.system(size: 12))
                                        .foregroundStyle(SettingsColors.textPrimary)
                                        .lineLimit(2)

                                    Spacer()

                                    Button {
                                        actions.remove(at: index)
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                            .font(.system(size: 14))
                                            .foregroundStyle(SettingsColors.textTertiary)
                                    }
                                    .buttonStyle(.plain)
                                    .focusable(false)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(Color.green.opacity(0.06))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }

                            Button {
                                showAddAction = true
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "plus.circle")
                                    Text(NSLocalizedString("添加动作", comment: "Add action"))
                                }
                                .font(.system(size: 12))
                                .foregroundStyle(SettingsColors.accent)
                            }
                            .buttonStyle(.plain)
                            .focusable(false)

                            if hasInvalidAIPrompt {
                                Label(
                                    NSLocalizedString("AI 动作的提示词不能为空", comment: "Smart rule: AI prompt cannot be empty"),
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    }
                }
                .padding(16)
            }
        }
        .frame(width: 450, height: 500)
        .background(SettingsColors.background)
        .sheet(isPresented: $showAddCondition) {
            ConditionEditorView { condition in
                conditions.append(condition)
            }
        }
        .sheet(isPresented: $showAddAction) {
            ActionEditorView { action in
                actions.append(action)
            }
        }
    }

    private func saveRule() {
        var rule = existingRule ?? SmartRule(
            name: name,
            conditions: conditions,
            actions: actions
        )

        rule.name = name
        rule.conditions = conditions
        rule.conditionLogic = conditionLogic
        rule.actions = actions
        rule.isEnabled = isEnabled

        onSave(rule)
        dismiss()
    }
}

// MARK: - Condition Editor

private struct ConditionEditorView: View {
    @Environment(\.dismiss) private var dismiss

    let onAdd: (RuleCondition) -> Void

    @State private var conditionType = 0
    @State private var textValue = ""
    @State private var selectedType = "text"
    @State private var compareOp = RuleCondition.CompareOp.greaterThan
    @State private var lengthValue = 1000

    let types = ["text", "image", "file", "url", "code", "color"]
    let typeNames = [
        NSLocalizedString("文本", comment: "Content type: text"),
        NSLocalizedString("图片", comment: "Content type: image"),
        NSLocalizedString("文件", comment: "Content type: file"),
        NSLocalizedString("链接", comment: "Content type: url"),
        NSLocalizedString("代码", comment: "Content type: code"),
        NSLocalizedString("颜色", comment: "Content type: color")
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(NSLocalizedString("取消", comment: "Cancel")) { dismiss() }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .foregroundStyle(SettingsColors.textSecondary)
                Spacer()
                Text(NSLocalizedString("添加条件", comment: "Add condition"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)
                Spacer()
                Button(NSLocalizedString("添加", comment: "Add")) { addCondition() }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .foregroundStyle(canAdd ? SettingsColors.accent : SettingsColors.textTertiary)
                    .disabled(!canAdd)
            }
            .padding(16)

            Rectangle()
                .fill(SettingsColors.divider)
                .frame(height: 1)

            VStack(spacing: 16) {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(NSLocalizedString("条件类型", comment: "Condition type"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(SettingsColors.textSecondary)
                            .textCase(.uppercase)

                        SettingsMenuPicker(selection: $conditionType, options: [
                            (0, NSLocalizedString("内容包含", comment: "Content contains")),
                            (1, NSLocalizedString("内容匹配正则", comment: "Content matches regex")),
                            (2, NSLocalizedString("内容类型", comment: "Content type")),
                            (3, NSLocalizedString("来源应用", comment: "Source application")),
                            (4, NSLocalizedString("拥有自定义标题", comment: "Has Custom Title")),
                            (5, NSLocalizedString("内容长度", comment: "Content length"))
                        ])
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }

                if conditionType != 4 {
                    SettingsCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(NSLocalizedString("条件值", comment: "Condition value"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(SettingsColors.textSecondary)
                                .textCase(.uppercase)

                            switch conditionType {
                            case 0, 1, 3:
                                SettingsTextField(placeholder: placeholder, text: $textValue)
                                    .frame(height: 20)
                                    .padding(8)
                                    .background(SettingsColors.surfaceVariant)
                                    .cornerRadius(6)
                            case 2:
                                SettingsMenuPicker(selection: $selectedType, options: Array(zip(types, typeNames)))
                            case 5:
                                HStack {
                                    SettingsMenuPicker(selection: $compareOp, options: [
                                        (RuleCondition.CompareOp.greaterThan, NSLocalizedString("大于", comment: "Greater than")),
                                        (RuleCondition.CompareOp.lessThan, NSLocalizedString("小于", comment: "Less than")),
                                        (RuleCondition.CompareOp.equals, NSLocalizedString("等于", comment: "Equals"))
                                    ])

                                    SettingsNumberField(value: $lengthValue)
                                        .frame(width: 60, height: 20)
                                        .padding(8)
                                        .background(SettingsColors.surfaceVariant)
                                        .cornerRadius(6)

                                    Text(NSLocalizedString("字符", comment: "Characters"))
                                        .font(.system(size: 13))
                                        .foregroundStyle(SettingsColors.textSecondary)

                                    Spacer()
                                }
                            default:
                                EmptyView()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    }
                }
            }
            .padding(16)
        }
        .frame(width: 360)
        .background(SettingsColors.background)
    }

    private var placeholder: String {
        switch conditionType {
        case 0: return NSLocalizedString("输入要包含的文本", comment: "Enter text to contain")
        case 1: return NSLocalizedString("输入正则表达式", comment: "Enter regular expression")
        case 3: return NSLocalizedString("输入应用名称", comment: "Enter application name")
        default: return ""
        }
    }

    private var canAdd: Bool {
        switch conditionType {
        case 0, 1, 3: return !textValue.isEmpty
        default: return true
        }
    }

    private func addCondition() {
        let condition: RuleCondition
        switch conditionType {
        case 0: condition = .contentContains(textValue)
        case 1: condition = .contentMatches(textValue)
        case 2: condition = .contentType(selectedType)
        case 3: condition = .sourceApp(textValue)
        case 4: condition = .hasCustomTitle
        case 5: condition = .contentLength(compareOp, lengthValue)
        default: return
        }

        onAdd(condition)
        dismiss()
    }
}

// MARK: - Action Editor

private struct ActionEditorView: View {
    @Environment(\.dismiss) private var dismiss

    let onAdd: (RuleAction) -> Void

    @State private var pluginService = ScriptPluginService.shared
    @State private var actionType = 0
    @State private var tagName = ""
    @State private var deleteMinutes = 60
    @State private var transformType = TransformType.jsonFormat
    @State private var selectedPluginId = ""
    @State private var aiPrompt = ""

    private var canAdd: Bool {
        switch actionType {
        case 0:
            return !tagName.isEmpty
        case 5:
            return !selectedPluginId.isEmpty
        case 6:
            return !aiPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        default:
            return true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(NSLocalizedString("取消", comment: "Cancel")) { dismiss() }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .foregroundStyle(SettingsColors.textSecondary)
                Spacer()
                Text(NSLocalizedString("添加动作", comment: "Add action"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)
                Spacer()
                Button(NSLocalizedString("添加", comment: "Add")) { addAction() }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .foregroundStyle(canAdd ? SettingsColors.accent : SettingsColors.textTertiary)
                    .disabled(!canAdd)
            }
            .padding(16)

            Rectangle()
                .fill(SettingsColors.divider)
                .frame(height: 1)

            VStack(spacing: 16) {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(NSLocalizedString("动作类型", comment: "Action type"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(SettingsColors.textSecondary)
                            .textCase(.uppercase)

                        Menu {
                            Button {
                                actionType = 0
                            } label: {
                                actionMenuLabel(
                                    NSLocalizedString("添加标签", comment: "Add tag"),
                                    isSelected: actionType == 0
                                )
                            }

                            Button {
                                actionType = 1
                            } label: {
                                actionMenuLabel(
                                    NSLocalizedString("标记敏感", comment: "Mark sensitive"),
                                    isSelected: actionType == 1
                                )
                            }

                            Button {
                                actionType = 2
                            } label: {
                                actionMenuLabel(
                                    NSLocalizedString("自动删除", comment: "Auto delete"),
                                    isSelected: actionType == 2
                                )
                            }

                            Menu(NSLocalizedString("转换", comment: "Transform")) {
                                ForEach(TransformType.allCases) { type in
                                    Button {
                                        actionType = 4
                                        transformType = type
                                    } label: {
                                        actionMenuLabel(
                                            NSLocalizedString(type.rawValue, comment: "Transform type display name"),
                                            isSelected: actionType == 4 && transformType == type,
                                            icon: type.icon
                                        )
                                    }
                                }
                            }

                            Menu(NSLocalizedString("脚本插件", comment: "Script plugins")) {
                                if scriptPlugins.isEmpty {
                                    Text(NSLocalizedString("没有安装脚本插件", comment: "No script plugins installed"))
                                } else {
                                    ForEach(scriptPlugins) { plugin in
                                        Button {
                                            actionType = 5
                                            selectedPluginId = plugin.id
                                        } label: {
                                            actionMenuLabel(
                                                plugin.name,
                                                isSelected: actionType == 5 && selectedPluginId == plugin.id,
                                                icon: plugin.displayIcon
                                            )
                                        }
                                    }
                                }
                            }

                            Button {
                                actionType = 6
                            } label: {
                                actionMenuLabel(
                                    NSLocalizedString("AI 自动化", comment: "Smart rule action: AI automation"),
                                    isSelected: actionType == 6,
                                    icon: "sparkles"
                                )
                            }

                            Divider()

                            Button {
                                actionType = 3
                            } label: {
                                actionMenuLabel(
                                    NSLocalizedString("不保存", comment: "Don't save"),
                                    isSelected: actionType == 3
                                )
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Text(selectedActionTitle)
                                    .font(.system(size: 13))
                                    .foregroundStyle(SettingsColors.textPrimary)
                                Spacer()
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(SettingsColors.textTertiary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(SettingsColors.surfaceVariant)
                            .cornerRadius(6)
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }

                if actionType == 0 || actionType == 2 {
                    SettingsCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(actionType == 0 ? NSLocalizedString("标签名", comment: "Tag name") : NSLocalizedString("延时", comment: "Delay"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(SettingsColors.textSecondary)
                                .textCase(.uppercase)

                            if actionType == 0 {
                                SettingsTextField(placeholder: NSLocalizedString("输入标签名称", comment: "Enter tag name"), text: $tagName)
                                    .frame(height: 20)
                                    .padding(8)
                                    .background(SettingsColors.surfaceVariant)
                                    .cornerRadius(6)
                            } else {
                                Stepper {
                                    Text(String(format: NSLocalizedString("%d 分钟后删除", comment: "Delete after minutes"), deleteMinutes))
                                } onIncrement: {
                                    deleteMinutes = nextAutoDeleteMinutes(after: deleteMinutes)
                                } onDecrement: {
                                    deleteMinutes = previousAutoDeleteMinutes(before: deleteMinutes)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    }
                }

                if actionType == 6 {
                    SettingsCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(NSLocalizedString("提示词（Prompt）", comment: "Smart rule AI action: prompt title"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(SettingsColors.textSecondary)
                                .textCase(.uppercase)

                            TextEditor(text: $aiPrompt)
                                .font(.system(size: 12))
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: 90, maxHeight: 120)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(SettingsColors.surfaceVariant)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(SettingsColors.divider.opacity(0.9), lineWidth: 1)
                                )

                            if aiPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(NSLocalizedString("提示词（Prompt）为必填项", comment: "Smart rule AI action: prompt required"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.red)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    }

                    SettingsCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(
                                NSLocalizedString("警告：将启用 AI 自动化高权限模式", comment: "Smart rule AI warning title"),
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.orange)

                            Text(NSLocalizedString("开启后，AI 将不再弹出确认，可直接调用内部工具。", comment: "Smart rule AI warning detail 1"))
                                .font(.system(size: 11))
                                .foregroundStyle(SettingsColors.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)

                            Text(NSLocalizedString("权限限制：只能处理触发该规则的这一条记录；不能操作其他记录；不能创建、修改或删除脚本插件。", comment: "Smart rule AI warning detail 2"))
                                .font(.system(size: 11))
                                .foregroundStyle(SettingsColors.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    }
                }
            }
            .padding(16)
        }
        .frame(width: 360)
        .background(SettingsColors.background)
    }

    private func addAction() {
        let action: RuleAction
        switch actionType {
        case 0: action = .addTag(tagName)
        case 1: action = .markSensitive
        case 2: action = .autoDelete(deleteMinutes)
        case 3: action = .ignore
        case 4: action = .transform(transformType.stableCode)
        case 5: action = .transform(RuleAction.scriptPluginTransformValue(pluginId: selectedPluginId))
        case 6: action = .aiPrompt(aiPrompt.trimmingCharacters(in: .whitespacesAndNewlines))
        default: return
        }

        onAdd(action)
        dismiss()
    }

    private var selectedActionTitle: String {
        switch actionType {
        case 0:
            return NSLocalizedString("添加标签", comment: "Add tag")
        case 1:
            return NSLocalizedString("标记敏感", comment: "Mark sensitive")
        case 2:
            return NSLocalizedString("自动删除", comment: "Auto delete")
        case 3:
            return NSLocalizedString("不保存", comment: "Don't save")
        case 4:
            let prefix = NSLocalizedString("转换", comment: "Transform")
            let name = NSLocalizedString(transformType.rawValue, comment: "Transform type display name")
            return "\(prefix) · \(name)"
        case 5:
            let prefix = NSLocalizedString("脚本插件", comment: "Script plugins")
            let name = selectedScriptPluginName
            if name.isEmpty { return prefix }
            return "\(prefix) · \(name)"
        case 6:
            return NSLocalizedString("AI 自动化", comment: "Smart rule action: AI automation")
        default:
            return NSLocalizedString("添加标签", comment: "Add tag")
        }
    }

    private var scriptPlugins: [ScriptPlugin] {
        pluginService.plugins.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private var selectedScriptPluginName: String {
        guard !selectedPluginId.isEmpty else { return "" }
        return scriptPlugins.first(where: { $0.id == selectedPluginId })?.name ?? selectedPluginId
    }

    private func nextAutoDeleteMinutes(after currentMinutes: Int) -> Int {
        let clampedMinutes = min(max(currentMinutes, 1), 1440)
        if clampedMinutes < 5 {
            return min(1440, clampedMinutes + 1)
        }

        let roundedUp = ((clampedMinutes + 4) / 5) * 5
        if roundedUp == clampedMinutes {
            return min(1440, clampedMinutes + 5)
        }
        return min(1440, roundedUp)
    }

    private func previousAutoDeleteMinutes(before currentMinutes: Int) -> Int {
        let clampedMinutes = min(max(currentMinutes, 1), 1440)
        if clampedMinutes <= 5 {
            return max(1, clampedMinutes - 1)
        }

        let roundedDown = (clampedMinutes / 5) * 5
        if roundedDown == clampedMinutes {
            return max(5, clampedMinutes - 5)
        }
        return max(5, roundedDown)
    }

    private func actionMenuLabel(_ title: String, isSelected: Bool, icon: String? = nil) -> some View {
        HStack(spacing: 8) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .frame(width: 14)
            }
            Text(title)
            Spacer()
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
            }
        }
    }
}

#Preview {
    SmartRulesView()
        .frame(width: 500, height: 500)
}
