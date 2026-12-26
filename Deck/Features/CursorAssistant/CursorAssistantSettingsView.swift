// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct CursorAssistantSettingsView: View {
    @State private var isEnabled = DeckUserDefaults.cursorAssistantEnabled
    @State private var triggerKey = CursorAssistantService.shared.triggerKey
    @State private var customTriggerShortcut = DeckUserDefaults.cursorAssistantCustomShortcut
    @State private var customTriggers = DeckUserDefaults.cursorAssistantTriggers
    @State private var templateBindings = CursorAssistantService.shared.getTemplateBindings()
    @State private var hasAccessibilityPermission = AccessibilityPermission.isGranted
    @State private var isAddingTrigger = false
    @State private var newWord = ""
    @State private var newTarget = TriggerTarget()

    private static let builtinTriggers = ["addr", "code", "color", "file", "image", "img", "js", "json", "link", "py", "swift", "text", "url"]
    private static let triggerTypes: [ClipItemType] = [.text, .url, .code, .image, .file, .color]

    var body: some View {
        SettingsPage {
            SettingsPageHeader(
                tab: .cursorAssistant,
                subtitle: NSLocalizedString("连按三下触发键以打开光标助手", comment: "Trigger by tapping key three times")
            )

            if isEnabled && !hasAccessibilityPermission {
                SettingsBanner(
                    .warning,
                    message: String(
                        format: NSLocalizedString("若要在光标处打开并自动粘贴，请在“系统设置”的“%@”中允许 Deck。", comment: "Cursor assistant needs a permission; the name of the list"),
                        AccessibilityPermission.listName
                    )
                ) {
                    Button(NSLocalizedString("打开设置", comment: "Go to settings")) {
                        AccessibilityGuide.shared.start { hasAccessibilityPermission = true }
                    }
                    .buttonStyle(SettingsButtonStyle())
                }
            }

            SettingsSection(NSLocalizedString("基本设置", comment: "Settings section: Basic Settings")) {
                SettingsToggleRow(
                    title: NSLocalizedString("启用光标助手", comment: "Enable Cursor Assistant"),
                    isOn: $isEnabled
                )
                .onChange(of: isEnabled) { _, newValue in
                    DeckUserDefaults.cursorAssistantEnabled = newValue
                    CursorAssistantService.shared.isEnabled = newValue
                    if newValue, InputMonitoringPermission.isMissing { _ = InputMonitoringPermission.tapFailed(isInUse: true) }
                }

                SettingsPickerRow(
                    title: NSLocalizedString("触发键", comment: "Trigger key"),
                    selection: $triggerKey,
                    options: CursorAssistantTriggerKey.allCases.map { ($0, "\($0.displayName)  \($0.symbol)") }
                )

                SettingsRow(
                    title: NSLocalizedString("自定义触发键", comment: "Custom trigger shortcut"),
                    subtitle: NSLocalizedString("点按，然后按下组合键，例如 ⌘K", comment: "Tap once then press a key combo"),
                    showDivider: false
                ) {
                    CursorAssistantCustomShortcutRecorderView(binding: $customTriggerShortcut)
                }
            }

            SettingsSection(NSLocalizedString("快捷键", comment: "Settings section: Shortcuts")) {
                SettingsKeysRow(title: NSLocalizedString("打开", comment: "Shortcut: Invoke"), keys: [triggerKey.symbol, "×3"])
                if !customTriggerShortcut.isEmpty {
                    SettingsKeysRow(
                        title: NSLocalizedString("打开（自定义）", comment: "Shortcut: Invoke with custom shortcut"),
                        keys: [customTriggerShortcut.displayString]
                    )
                }
                SettingsKeysRow(title: NSLocalizedString("选择", comment: "Shortcut: Select"), keys: ["↑", "↓"])
                SettingsKeysRow(title: NSLocalizedString("下一项/上一项", comment: "Emacs next previous"), keys: ["⌃N", "⌃P"])
                SettingsKeysRow(title: NSLocalizedString("选择（启用 Vim 模式后）", comment: "Shortcut: Cursor assistant Vim select"), keys: ["j", "k"])
                SettingsKeysRow(title: NSLocalizedString("快选", comment: "Shortcut: Quick select"), keys: ["1–9"])
                SettingsKeysRow(title: NSLocalizedString("粘贴", comment: "Shortcut: Paste"), keys: ["↩"])
                SettingsKeysRow(title: NSLocalizedString("关闭", comment: "Shortcut: Close"), keys: ["Esc"], showDivider: false)
            }

            SettingsSection(NSLocalizedString("触发词", comment: "Trigger word")) {
                SettingsRow(
                    title: NSLocalizedString("内置触发词", comment: "Settings section: Built-in Triggers"),
                    subtitle: Self.builtinTriggers.joined(separator: "  ")
                )

                ForEach(customTriggers.keys.sorted(), id: \.self) { word in
                    let types = customTriggers[word]?.compactMap { ClipItemType(rawValue: $0) } ?? []
                    triggerRow(word: word, detail: types.map(\.displayName).joined(separator: NSLocalizedString("、", comment: "List separator"))) {
                        CursorAssistantService.shared.removeTriggerWord(word)
                        customTriggers = DeckUserDefaults.cursorAssistantTriggers
                    }
                }

                ForEach(templateBindings, id: \.word) { binding in
                    triggerRow(word: binding.word, detail: NSLocalizedString("模版库", comment: "Template Library") + " · " + binding.library.name) {
                        CursorAssistantService.shared.unbindTriggerWordFromTemplate(binding.word)
                        templateBindings = CursorAssistantService.shared.getTemplateBindings()
                    }
                }

                if isAddingTrigger {
                    addTriggerRow
                }

                Button {
                    isAddingTrigger = true
                } label: {
                    SettingsAddRowLabel(title: NSLocalizedString("添加触发词", comment: "Add trigger word"))
                }
                .buttonStyle(.plain)
                .disabled(isAddingTrigger)
            }
        }
        .onAppear {
            hasAccessibilityPermission = AccessibilityPermission.isGranted
            triggerKey = CursorAssistantService.shared.triggerKey
            customTriggerShortcut = CursorAssistantService.shared.customTriggerShortcut
        }
        .onChange(of: triggerKey) { _, newValue in
            CursorAssistantService.shared.triggerKey = newValue
        }
        .onChange(of: customTriggerShortcut) { _, newValue in
            CursorAssistantService.shared.customTriggerShortcut = newValue
        }
    }

    private func triggerRow(word: String, detail: String, onRemove: @escaping () -> Void) -> some View {
        SettingsRow(title: word, subtitle: detail) {
            SettingsIconButton(systemName: "minus.circle", help: NSLocalizedString("删除", comment: "Delete"), action: onRemove)
        }
    }

    private var addTriggerRow: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                SettingsTextField(
                    placeholder: NSLocalizedString("输入触发词…", comment: "Enter trigger word placeholder"),
                    text: $newWord,
                    monospaced: true,
                    onSubmit: addTrigger
                )
                .frame(width: 140)

                SettingsMenuTrigger(matchesWidth: true, entries: targetEntries) { isOpen in
                    HStack(spacing: 6) {
                        Text(targetTitle)
                            .lineLimit(1)
                            .foregroundStyle(SettingsColors.textPrimary)
                        Spacer(minLength: 6)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(SettingsColors.textSecondary)
                    }
                    .font(.system(size: SettingsMetrics.titleFontSize))
                    .padding(.horizontal, SettingsMenuMetrics.rowHorizontalPadding)
                    .frame(height: SettingsMetrics.controlHeight)
                    .background {
                        RoundedRectangle(cornerRadius: SettingsMetrics.controlRadius, style: .continuous)
                            .fill(isOpen ? SettingsColors.controlPressed : SettingsColors.surfaceVariant)
                    }
                }

                Button(NSLocalizedString("取消", comment: "Cancel")) {
                    resetAddForm()
                }
                .buttonStyle(SettingsButtonStyle())
                Button(NSLocalizedString("添加", comment: "Add"), action: addTrigger)
                    .buttonStyle(SettingsButtonStyle(role: .primary))
                    .disabled(!canAddTrigger)
            }
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.vertical, 10)
            SettingsDivider()
        }
    }

    private var canAddTrigger: Bool {
        !newWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (newTarget.libraryID != nil || !newTarget.types.isEmpty)
    }

    private var targetTitle: String {
        if let id = newTarget.libraryID, let library = TemplateLibraryService.shared.getLibrary(byId: id) {
            return library.name
        }
        return Self.triggerTypes
            .filter(newTarget.types.contains)
            .map(\.displayName)
            .joined(separator: NSLocalizedString("、", comment: "List separator"))
    }

    private func targetEntries() -> [SettingsMenuEntry] {
        var entries: [SettingsMenuEntry] = [.header(NSLocalizedString("内容类型", comment: "Content types"))]
        for type in Self.triggerTypes {
            entries.append(.item(
                type.displayName,
                icon: .symbol(type.icon),
                isChecked: newTarget.libraryID == nil && newTarget.types.contains(type),
                keepsMenuOpen: true
            ) {
                newTarget.libraryID = nil
                if newTarget.types.contains(type) {
                    newTarget.types.remove(type)
                } else {
                    newTarget.types.insert(type)
                }
            })
        }
        let libraries = TemplateLibraryService.shared.libraries
        if !libraries.isEmpty {
            entries.append(.separator)
            entries.append(.header(NSLocalizedString("模版库", comment: "Template Library")))
            for library in libraries {
                entries.append(.item(library.name, icon: .symbol("text.quote"), isChecked: newTarget.libraryID == library.id) {
                    newTarget.libraryID = library.id
                    newTarget.types = []
                })
            }
        }
        return entries
    }

    private func addTrigger() {
        let word = newWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canAddTrigger else { return }
        if let id = newTarget.libraryID, let library = TemplateLibraryService.shared.getLibrary(byId: id) {
            CursorAssistantService.shared.bindTriggerWordToTemplate(word, library: library)
            templateBindings = CursorAssistantService.shared.getTemplateBindings()
        } else {
            CursorAssistantService.shared.addTriggerWord(word, types: Self.triggerTypes.filter(newTarget.types.contains))
            customTriggers = DeckUserDefaults.cursorAssistantTriggers
        }
        resetAddForm()
    }

    private func resetAddForm() {
        isAddingTrigger = false
        newWord = ""
        newTarget = TriggerTarget()
    }
}

/// What a new trigger word brings up: clipboard items of some types, or a template library.
private struct TriggerTarget {
    var types: Set<ClipItemType> = [.text]
    var libraryID: UUID?
}
