// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

struct CursorAssistantSettingsView: View {
    @State private var isEnabled = DeckUserDefaults.cursorAssistantEnabled
    @State private var triggerKey = CursorAssistantService.shared.triggerKey
    @State private var customTriggerShortcut = DeckUserDefaults.cursorAssistantCustomShortcut
    @State private var customTriggers = DeckUserDefaults.cursorAssistantTriggers
    @State private var templateBindings = CursorAssistantService.shared.getTemplateBindings()
    @State private var newTriggerWord = ""
    @State private var selectedTypes: Set<ClipItemType> = []
    @State private var showAddTrigger = false
    @State private var hasAccessibilityPermission: Bool = AXIsProcessTrusted()

    private let builtinTriggers: [String: [ClipItemType]] = [
        "json": [.code],
        "code": [.code],
        "url": [.url],
        "link": [.url],
        "addr": [.url, .text],
        "img": [.image],
        "image": [.image],
        "file": [.file],
        "color": [.color],
        "text": [.text],
        "swift": [.code],
        "py": [.code],
        "js": [.code],
    ]

    private var triggerKeyDisplayName: String {
        triggerKey.displayName
    }

    private var customShortcutDisplayName: String {
        customTriggerShortcut.displayString
    }

    private var shortcutItems: [(String, String)] {
        var items: [(String, String)] = [
            ("\(triggerKeyDisplayName) ×3", NSLocalizedString("唤起", comment: "Shortcut: Invoke"))
        ]
        if !customTriggerShortcut.isEmpty {
            items.append((customShortcutDisplayName, NSLocalizedString("唤起（自定义）", comment: "Shortcut: Invoke with custom shortcut")))
        }
        items.append(contentsOf: [
            ("↑ ↓", NSLocalizedString("选择", comment: "Shortcut: Select")),
            ("⌃N / ⌃P", NSLocalizedString("下一项 / 上一项", comment: "Shortcut: Cursor assistant Emacs select")),
            ("j / k", NSLocalizedString("选择（启用 Vim 模式后）", comment: "Shortcut: Cursor assistant Vim select")),
            ("1-9", NSLocalizedString("快选", comment: "Shortcut: Quick select")),
            ("⏎", NSLocalizedString("粘贴", comment: "Shortcut: Paste")),
            ("Esc", NSLocalizedString("关闭", comment: "Shortcut: Close"))
        ])
        return items
    }

    var body: some View {
        SettingsScrollPage {
            VStack(spacing: 16) {
                SettingsCard {
                    SettingsSection(NSLocalizedString("基本设置", comment: "Settings section: Basic Settings")) {
                        SettingsToggleRow(
                            icon: "cursorarrow.click.badge.clock",
                            iconColor: .purple,
                            title: NSLocalizedString("启用光标助手", comment: "Enable Cursor Assistant"),
                            subtitle: NSLocalizedString("快速敲击触发键三次唤起助手", comment: "Trigger by tapping key three times"),
                            isOn: $isEnabled
                        )
                        .onChange(of: isEnabled) { _, newValue in
                            DeckUserDefaults.cursorAssistantEnabled = newValue
                            CursorAssistantService.shared.isEnabled = newValue
                        }

                        if isEnabled && !hasAccessibilityPermission {
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                    .font(.system(size: 14))
                                Text(NSLocalizedString("需要辅助功能权限才能使用屏幕上下文检测和自动粘贴", comment: "Accessibility permission required"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(SettingsColors.textSecondary)
                                Spacer()
                                Button(NSLocalizedString("去设置", comment: "Go to settings")) {
                                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                                .buttonStyle(.bordered)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.orange.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .padding(.horizontal, 16)
                        }

                        SettingsRow(icon: "keyboard", iconColor: SettingsColors.accent, title: NSLocalizedString("触发键", comment: "Trigger key")) {
                            SettingsMenuPicker(
                                selection: $triggerKey,
                                options: CursorAssistantTriggerKey.allCases.map { ($0, "\($0.displayName)  \($0.symbol)") }
                            )
                        }

                        SettingsRow(
                            icon: "command.square",
                            iconColor: .blue,
                            title: NSLocalizedString("自定义触发键", comment: "Custom trigger shortcut"),
                            subtitle: NSLocalizedString("点一下后按组合键，例如 Command + K", comment: "Tap once then press a key combo"),
                            showDivider: false
                        ) {
                            CursorAssistantCustomShortcutRecorderView(binding: $customTriggerShortcut)
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("使用说明", comment: "Settings section: Usage Instructions")) {
                        SettingsCardContent {
                            VStack(alignment: .leading, spacing: 10) {
                                UsageStepRow(step: 1, text: NSLocalizedString("输入触发词（如 json、url、code）", comment: "Usage step 1"))
                                UsageStepRow(step: 2, text: String(format: NSLocalizedString("快速敲击 %@ 键三次唤起助手", comment: "Usage step 2"), triggerKeyDisplayName))
                                UsageStepRow(
                                    step: 3,
                                    text: customTriggerShortcut.isEmpty
                                        ? NSLocalizedString("可选：设置“自定义触发键”，按一次组合键也能唤起", comment: "Usage step custom optional")
                                        : String(format: NSLocalizedString("或直接按 %@ 唤起助手", comment: "Usage step custom shortcut"), customShortcutDisplayName)
                                )
                                UsageStepRow(step: 4, text: NSLocalizedString("使用 ↑/↓、⌃N/⌃P 选择；启用 Vim 模式后也支持 j/k，Enter 粘贴", comment: "Usage step 3"))
                            }
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("快捷键", comment: "Settings section: Shortcuts")) {
                        SettingsShortcutsRow(shortcuts: shortcutItems)
                    }
                }

                SettingsSection(NSLocalizedString("内置触发词", comment: "Settings section: Built-in Triggers")) {
                    VStack(alignment: .leading, spacing: 12) {
                        FlowLayout(spacing: 8) {
                            ForEach(Array(builtinTriggers.keys.sorted()), id: \.self) { word in
                                TriggerWordBadge(
                                    word: word,
                                    types: builtinTriggers[word] ?? [],
                                    isBuiltin: true
                                )
                            }
                        }
                    }
                    .padding(16)
                }

                SettingsSection(NSLocalizedString("自定义触发词", comment: "Settings section: Custom Triggers")) {
                    VStack(alignment: .leading, spacing: 12) {
                        if customTriggers.isEmpty && templateBindings.isEmpty {
                            Text(NSLocalizedString("暂无自定义触发词", comment: "No custom triggers"))
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textTertiary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            FlowLayout(spacing: 8) {
                                ForEach(Array(customTriggers.keys.sorted()), id: \.self) { word in
                                    let types = customTriggers[word]?.compactMap { ClipItemType(rawValue: $0) } ?? []
                                    TriggerWordBadge(
                                        word: word,
                                        types: types,
                                        isBuiltin: false,
                                        onDelete: {
                                            CursorAssistantService.shared.removeTriggerWord(word)
                                            customTriggers = DeckUserDefaults.cursorAssistantTriggers
                                        }
                                    )
                                }

                                ForEach(templateBindings, id: \.word) { binding in
                                    TemplateBindingBadge(
                                        word: binding.word,
                                        library: binding.library,
                                        onDelete: {
                                            CursorAssistantService.shared.unbindTriggerWordFromTemplate(binding.word)
                                            templateBindings = CursorAssistantService.shared.getTemplateBindings()
                                        }
                                    )
                                }
                            }
                        }
                    }
                    .padding(16)
                } accessory: {
                    SettingsIconButton(systemName: "plus", help: NSLocalizedString("添加", comment: "Add")) {
                        showAddTrigger = true
                    }
                }

                SettingsCard {
                    SettingsInfoContent(
                        icon: "lightbulb",
                        iconColor: .yellow,
                        title: NSLocalizedString("提示", comment: "Tips"),
                        items: [
                            customTriggerShortcut.isEmpty
                                ? NSLocalizedString("光标助手会在您输入触发词后快速敲击触发键三次时，在光标位置显示匹配的剪贴板内容。如果没有输入触发词，则显示最近的剪贴板项目。", comment: "Cursor Assistant tip")
                                : String(format: NSLocalizedString("光标助手支持两种唤起方式：快速敲击触发键三次，或直接按 %@。输入触发词后会优先匹配对应内容。", comment: "Cursor Assistant tip with custom shortcut"), customShortcutDisplayName)
                        ]
                    )
                }
            }
        }
        .onAppear {
            hasAccessibilityPermission = AXIsProcessTrusted()
            triggerKey = CursorAssistantService.shared.triggerKey
            customTriggerShortcut = CursorAssistantService.shared.customTriggerShortcut
        }
        .onChange(of: triggerKey) { _, newValue in
            CursorAssistantService.shared.triggerKey = newValue
        }
        .onChange(of: customTriggerShortcut) { _, newValue in
            CursorAssistantService.shared.customTriggerShortcut = newValue
        }
        .sheet(isPresented: $showAddTrigger) {
            AddTriggerSheet(
                onAdd: { word, types in
                    CursorAssistantService.shared.addTriggerWord(word, types: types)
                    customTriggers = DeckUserDefaults.cursorAssistantTriggers
                },
                onBindTemplate: { word, library in
                    CursorAssistantService.shared.bindTriggerWordToTemplate(word, library: library)
                    templateBindings = CursorAssistantService.shared.getTemplateBindings()
                }
            )
        }
    }
}

private struct UsageStepRow: View {
    let step: Int
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(step).")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(SettingsColors.textSecondary)
                .frame(width: 16, alignment: .leading)
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(SettingsColors.textPrimary)
        }
    }
}
