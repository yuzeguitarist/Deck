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
                footer: ruleService.rules.isEmpty ? nil : NSLocalizedString("规则按列表顺序运行。", comment: "Smart rules: rules run in list order")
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
            let details = ruleService.importConfirmationDetails(for: alertData.rules).message
            return Alert(
                title: Text(NSLocalizedString("导入规则", comment: "Import rules")),
                message: Text(
                    String.localizedStringWithFormat(
                        NSLocalizedString("确定要导入 %d 条规则吗？\n来源: %@", comment: "Confirm import rules"),
                        alertData.rules.count,
                        alertData.fileName
                    ) + "\n\n" + details
                ),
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
                    log.error("Smart Rule import could not access the file")
                    continue
                }
                defer { url.stopAccessingSecurityScopedResource() }

                do {
                    let rules = try ruleService.importRules(from: url)
                    allRules.append(contentsOf: rules)
                    fileNames.append(url.lastPathComponent)
                } catch {
                    log.error("Smart Rule import failed", code: (error as NSError).code)
                }
            }

            if !allRules.isEmpty {
                let displayName = fileNames.count == 1 ? fileNames[0] : fileNames.joined(separator: ", ")
                importAlert = ImportAlertData(rules: allRules, fileName: displayName)
            }

        case .failure(let error):
            log.error("Smart Rule file picker failed", code: (error as NSError).code)
        }
    }
}
