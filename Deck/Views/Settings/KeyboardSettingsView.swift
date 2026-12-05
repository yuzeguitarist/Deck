// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

struct KeyboardSettingsView: View {
    @State private var currentShortcut: KeyboardShortcut = HotKeyManager.shared.getHotKey(key: "app_launch")?.shortcut ?? .defaultAppLaunch
    @State private var vimEnabled = DeckUserDefaults.vimNavigationEnabled
    @State private var vimStartInInsertMode = DeckUserDefaults.vimStartInInsertMode
    @State private var vimVerticalDirection = DeckUserDefaults.vimVerticalDirection
    @State private var doubleOptionToggle = DeckUserDefaults.doubleOptionToToggle
    @State private var doubleCommandToggle = DeckUserDefaults.doubleCommandToToggle
    @State private var typingPasteEnabled = DeckUserDefaults.typingPasteEnabled
    @State private var typingPasteShortcut = DeckUserDefaults.typingPasteShortcut
    @State private var queuePasteShortcut = DeckUserDefaults.queuePasteShortcut
    @State private var quickPasteNumberModifier = DeckUserDefaults.quickPasteNumberModifier
    @State private var queueQuickSelectAnchor = DeckUserDefaults.queueQuickSelectAnchor

    private var typingPasteShortcutText: String {
        let display = typingPasteShortcut.displayString
        return display.isEmpty ? KeyboardShortcut.defaultTypingPaste.displayString : display
    }

    private var typingPasteHintText: String {
        String(
            format: NSLocalizedString("使用 %@ 将剪贴板内容模拟键盘输入粘贴，适合无法直接粘贴的场景。", comment: "Typing paste shortcut hint"),
            typingPasteShortcutText
        )
    }

    private var queueQuickSelectHintText: String {
        switch queueQuickSelectAnchor {
        case .leftmost:
            return String(
                format: NSLocalizedString("当前模式下，%@1 始终对应最左侧卡片，%@2 对应左起第二张。", comment: "Queue quick select hint: leftmost anchor"),
                quickPasteNumberModifier.symbol,
                quickPasteNumberModifier.symbol
            )
        case .focused:
            return String(
                format: NSLocalizedString("当前模式下，%@1 对应当前聚焦卡片，%@2 会选择它右侧的下一张。", comment: "Queue quick select hint: focused anchor"),
                quickPasteNumberModifier.symbol,
                quickPasteNumberModifier.symbol
            )
        }
    }

    var body: some View {
        SettingsPage {
            SettingsSection(NSLocalizedString("全局快捷键", comment: "Settings section: Global Shortcuts")) {
                SettingsRow(title: NSLocalizedString("显示/隐藏 Deck", comment: "Show/Hide Deck")) {
                    ShortcutRecorderView("app_launch", binding: $currentShortcut)
                }

                SettingsToggleRow(
                    title: NSLocalizedString("双击 Option 显示/隐藏", comment: "Double tap Option"),
                    subtitle: NSLocalizedString("需要辅助功能权限", comment: "Requires accessibility permission"),
                    isOn: $doubleOptionToggle
                )
                .onChange(of: doubleOptionToggle) { _, newValue in
                    DeckUserDefaults.doubleOptionToToggle = newValue
                    HotKeyManager.shared.updateModifierTapEnabled(newValue)
                }

                SettingsToggleRow(
                    title: NSLocalizedString("双击 Command 显示/隐藏", comment: "Double tap Command"),
                    subtitle: NSLocalizedString("需要辅助功能权限", comment: "Requires accessibility permission"),
                    isOn: $doubleCommandToggle,
                    showDivider: false
                )
                .onChange(of: doubleCommandToggle) { _, newValue in
                    DeckUserDefaults.doubleCommandToToggle = newValue
                    HotKeyManager.shared.updateCommandModifierTapEnabled(newValue)
                }
            }

            SettingsSection(NSLocalizedString("标准快捷键", comment: "Settings section: Standard Shortcuts")) {
                SettingsPickerRow(
                    title: NSLocalizedString("主面板数字快贴修饰键", comment: "Main panel quick paste modifier title"),
                    subtitle: NSLocalizedString("用于 Command + P 面板内 1-9 快速粘贴；队列模式下同样用于选择/取消", comment: "Main panel quick paste modifier subtitle"),
                    selection: $quickPasteNumberModifier,
                    options: QuickPasteNumberModifier.allCases.map { ($0, $0.displayName) }
                )
                .onChange(of: quickPasteNumberModifier) { _, newValue in
                    DeckUserDefaults.quickPasteNumberModifier = newValue
                }

                SettingsKeysRow(title: NSLocalizedString("导航选择", comment: "Navigate"), keys: ["↑", "↓", "←", "→"])
                SettingsKeysRow(title: NSLocalizedString("下一项 / 上一项", comment: "Emacs next previous"), keys: ["⌃N", "⌃P"])
                SettingsKeysRow(title: NSLocalizedString("横版模式右移 / 左移", comment: "Emacs forward backward for horizontal layout"), keys: ["⌃F", "⌃B"])
                SettingsKeysRow(title: NSLocalizedString("粘贴", comment: "Paste"), keys: ["↩"])
                SettingsKeysRow(title: NSLocalizedString("删除", comment: "Delete"), keys: ["⌫"])
                SettingsKeysRow(title: NSLocalizedString("关闭", comment: "Close"), keys: ["Esc"], showDivider: false)
            }

            SettingsSection(
                NSLocalizedString("模拟键盘输入粘贴", comment: "Typing paste setting title"),
                footer: typingPasteEnabled ? typingPasteHintText : nil
            ) {
                SettingsToggleRow(
                    title: NSLocalizedString("模拟键盘输入粘贴", comment: "Paste by typing"),
                    isOn: $typingPasteEnabled,
                    showDivider: typingPasteEnabled
                )
                .onChange(of: typingPasteEnabled) { _, newValue in
                    DeckUserDefaults.typingPasteEnabled = newValue
                }

                if typingPasteEnabled {
                    SettingsRow(title: NSLocalizedString("快捷键", comment: "Shortcut"), showDivider: false) {
                        TypingPasteShortcutRecorderView(
                            binding: $typingPasteShortcut,
                            defaultShortcut: .defaultTypingPaste
                        ) { newValue in
                            typingPasteShortcut = newValue
                            DeckUserDefaults.typingPasteShortcut = newValue
                        }
                    }
                }
            }

            SettingsSection(
                NSLocalizedString("队列模式", comment: "Settings section: Queue Mode"),
                footer: NSLocalizedString("在队列模式下可批量选择多条记录，按顺序粘贴到任意应用。", comment: "Queue mode hint")
            ) {
                SettingsKeysRow(title: NSLocalizedString("开启/退出", comment: "Queue mode: toggle"), keys: ["⌥", "Q"])
                SettingsKeysRow(
                    title: NSLocalizedString("选择/取消", comment: "Queue mode: select"),
                    keys: [quickPasteNumberModifier.symbol, "1–9"]
                )

                SettingsPickerRow(
                    title: NSLocalizedString("数字映射起点", comment: "Queue mode quick select anchor title"),
                    subtitle: queueQuickSelectHintText,
                    selection: $queueQuickSelectAnchor,
                    options: QueueQuickSelectAnchor.allCases.map { ($0, $0.displayName) }
                )
                .onChange(of: queueQuickSelectAnchor) { _, newValue in
                    DeckUserDefaults.queueQuickSelectAnchor = newValue
                }

                SettingsRow(
                    title: NSLocalizedString("依次粘贴快捷键", comment: "Queue paste shortcut title"),
                    subtitle: NSLocalizedString("清空即关闭；关闭后可把 ⌘⇧V 设为显示/隐藏 Deck", comment: "Queue paste shortcut subtitle"),
                    showDivider: false
                ) {
                    CursorAssistantCustomShortcutRecorderView(binding: $queuePasteShortcut, target: .queuePaste)
                }
                .onChange(of: queuePasteShortcut) { _, newValue in
                    DeckUserDefaults.queuePasteShortcut = newValue
                }
            }

            SettingsSection(NSLocalizedString("VIM 模式", comment: "Settings section: VIM Mode")) {
                SettingsToggleRow(
                    title: NSLocalizedString("启用 Vim 风格导航", comment: "Enable Vim navigation"),
                    subtitle: NSLocalizedString("为开发者设计的高效导航方式", comment: "Vim navigation subtitle"),
                    isOn: $vimEnabled,
                    showDivider: vimEnabled
                )
                .onChange(of: vimEnabled) { _, newValue in
                    DeckUserDefaults.vimNavigationEnabled = newValue
                }

                if vimEnabled {
                    SettingsToggleRow(
                        title: NSLocalizedString("默认进入插入模式", comment: "Vim: Start in insert mode"),
                        subtitle: NSLocalizedString("打开面板后直接输入搜索，按 Esc 回到普通模式且保留输入", comment: "Vim insert mode description"),
                        isOn: $vimStartInInsertMode
                    )
                    .onChange(of: vimStartInInsertMode) { _, newValue in
                        DeckUserDefaults.vimStartInInsertMode = newValue
                    }

                    SettingsPickerRow(
                        title: NSLocalizedString("j/k 竖版导航方向", comment: "Vim vertical direction setting title"),
                        subtitle: NSLocalizedString("仅影响竖版模式中的 j/k；横版继续按应用默认逻辑", comment: "Vim vertical direction setting subtitle"),
                        selection: $vimVerticalDirection,
                        options: [
                            (.jDownKUp, NSLocalizedString("j↓ k↑", comment: "Vim vertical direction: j down k up")),
                            (.jUpKDown, NSLocalizedString("j↑ k↓", comment: "Vim vertical direction: j up k down"))
                        ]
                    )
                    .onChange(of: vimVerticalDirection) { _, newValue in
                        DeckUserDefaults.vimVerticalDirection = newValue
                    }

                    SettingsKeysRow(title: NSLocalizedString("横版模式向左 / 向右", comment: "Vim: hl directions"), keys: ["h", "l"])
                    SettingsKeysRow(
                        title: vimVerticalDirection == .jUpKDown
                            ? NSLocalizedString("j 向上 / k 向下", comment: "Vim: vertical jk reversed directions")
                            : NSLocalizedString("j 向下 / k 向上", comment: "Vim: vertical jk directions"),
                        keys: ["j", "k"]
                    )
                    SettingsKeysRow(title: NSLocalizedString("搜索", comment: "Vim: search"), keys: ["/"])
                    SettingsKeysRow(title: NSLocalizedString("删除", comment: "Vim: delete"), keys: ["x"])
                    SettingsKeysRow(title: NSLocalizedString("复制置顶", comment: "Vim: yank"), keys: ["y"], showDivider: false)
                }
            }
        }
    }
}
