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

    private var standardShortcuts: [(String, String)] {
        var shortcuts: [(String, String)] = [
            ("↑↓←→", NSLocalizedString("导航选择", comment: "Navigate")),
            ("⌃N / ⌃P", NSLocalizedString("下一项 / 上一项", comment: "Emacs next previous")),
            ("⌃F / ⌃B", NSLocalizedString("横版模式右移 / 左移", comment: "Emacs forward backward for horizontal layout")),
            ("⏎", NSLocalizedString("粘贴", comment: "Paste"))
        ]

        if typingPasteEnabled {
            shortcuts.append((typingPasteShortcutText, NSLocalizedString("模拟键盘输入粘贴", comment: "Paste by typing")))
        }

        shortcuts.append(contentsOf: [
            ("⌫", NSLocalizedString("删除", comment: "Delete")),
            ("Esc", NSLocalizedString("关闭", comment: "Close"))
        ])

        return shortcuts
    }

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

    private var quickPasteNumberShortcutText: String {
        "\(quickPasteNumberModifier.symbol)1-9"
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

    private var globalShortcutHintText: String {
        let display = currentShortcut.displayString.isEmpty ? "—" : currentShortcut.displayString
        return String(
            format: NSLocalizedString("当前快捷键：%@（可自定义）", comment: "Current shortcut hint"),
            display
        )
    }

    private var vimShortcuts: [(String, String)] {
        let jkDescription = vimVerticalDirection == .jUpKDown
            ? NSLocalizedString("j 向上 / k 向下", comment: "Vim: vertical jk reversed directions")
            : NSLocalizedString("j 向下 / k 向上", comment: "Vim: vertical jk directions")

        return [
            ("h / l", NSLocalizedString("横版模式向左 / 向右", comment: "Vim: hl directions")),
            ("j / k", jkDescription),
            ("/", NSLocalizedString("搜索", comment: "Vim: search")),
            ("x", NSLocalizedString("删除", comment: "Vim: delete")),
            ("y", NSLocalizedString("复制置顶", comment: "Vim: yank"))
        ]
    }

    var body: some View {
        SettingsScrollPage {
            VStack(spacing: 16) {
                SettingsCard {
                    SettingsSection(NSLocalizedString("全局快捷键", comment: "Settings section: Global Shortcuts")) {
                        SettingsRow(icon: "keyboard", iconColor: SettingsColors.accent, title: NSLocalizedString("显示/隐藏 Deck", comment: "Show/Hide Deck")) {
                            ShortcutRecorderView("app_launch", binding: $currentShortcut)
                        }

                        SettingsToggleRow(
                            icon: "option",
                            iconColor: .orange,
                            title: NSLocalizedString("双击 Option 显示/隐藏", comment: "Double tap Option"),
                            subtitle: NSLocalizedString("需要辅助功能权限", comment: "Requires accessibility permission"),
                            isOn: $doubleOptionToggle
                        )
                        .onChange(of: doubleOptionToggle) { _, newValue in
                            DeckUserDefaults.doubleOptionToToggle = newValue
                            HotKeyManager.shared.updateModifierTapEnabled(newValue)
                        }

                        SettingsToggleRow(
                            icon: "command",
                            iconColor: .blue,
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
                }

                SettingsCard {
                    SettingsHintRow(globalShortcutHintText, showDivider: false)
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("VIM 模式", comment: "Settings section: VIM Mode")) {
                        SettingsToggleRow(
                            icon: "chevron.left.forwardslash.chevron.right",
                            iconColor: .green,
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
                                icon: "text.cursor",
                                iconColor: .blue,
                                title: NSLocalizedString("默认进入插入模式", comment: "Vim: Start in insert mode"),
                                subtitle: NSLocalizedString("打开面板后直接输入搜索，按 Esc 回到普通模式且保留输入", comment: "Vim insert mode description"),
                                isOn: $vimStartInInsertMode
                            )
                            .onChange(of: vimStartInInsertMode) { _, newValue in
                                DeckUserDefaults.vimStartInInsertMode = newValue
                            }

                            SettingsPickerRow(
                                icon: "arrow.up.arrow.down",
                                iconColor: .mint,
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

                            SettingsShortcutsRow(shortcuts: vimShortcuts)
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("模拟键盘输入粘贴", comment: "Typing paste setting title")) {
                        SettingsToggleRow(
                            icon: "keyboard",
                            iconColor: .purple,
                            title: NSLocalizedString("模拟键盘输入粘贴", comment: "Paste by typing"),
                            subtitle: typingPasteHintText,
                            isOn: $typingPasteEnabled,
                            showDivider: typingPasteEnabled
                        )
                        .onChange(of: typingPasteEnabled) { _, newValue in
                            DeckUserDefaults.typingPasteEnabled = newValue
                        }

                        if typingPasteEnabled {
                            SettingsRow(
                                icon: "command",
                                iconColor: .purple,
                                title: NSLocalizedString("快捷键", comment: "Shortcut"),
                                showDivider: false
                            ) {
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
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("标准快捷键", comment: "Settings section: Standard Shortcuts")) {
                        SettingsPickerRow(
                            icon: "number.square",
                            iconColor: .orange,
                            title: NSLocalizedString("主面板数字快贴修饰键", comment: "Main panel quick paste modifier title"),
                            subtitle: NSLocalizedString("用于 Command + P 面板内 1-9 快速粘贴；队列模式下同样用于选择/取消", comment: "Main panel quick paste modifier subtitle"),
                            selection: $quickPasteNumberModifier,
                            options: QuickPasteNumberModifier.allCases.map { ($0, $0.displayName) }
                        )
                        .onChange(of: quickPasteNumberModifier) { _, newValue in
                            DeckUserDefaults.quickPasteNumberModifier = newValue
                        }

                        SettingsShortcutsRow(shortcuts: standardShortcuts)
                        if typingPasteEnabled {
                            SettingsHintRow(typingPasteHintText, showDivider: false)
                        }
                    }
                }

                SettingsCard {
                    SettingsSection(NSLocalizedString("队列模式", comment: "Settings section: Queue Mode")) {
                        SettingsPickerRow(
                            icon: "scope",
                            iconColor: .orange,
                            title: NSLocalizedString("数字映射起点", comment: "Queue mode quick select anchor title"),
                            subtitle: NSLocalizedString("只影响队列模式下 1-9 的选择/取消逻辑", comment: "Queue mode quick select anchor subtitle"),
                            selection: $queueQuickSelectAnchor,
                            options: QueueQuickSelectAnchor.allCases.map { ($0, $0.displayName) }
                        )
                        .onChange(of: queueQuickSelectAnchor) { _, newValue in
                            DeckUserDefaults.queueQuickSelectAnchor = newValue
                        }

                        SettingsRow(
                            icon: "command",
                            iconColor: .orange,
                            title: NSLocalizedString("依次粘贴快捷键", comment: "Queue paste shortcut title"),
                            subtitle: NSLocalizedString("清空即关闭；关闭后可把 ⌘⇧V 设为显示/隐藏 Deck", comment: "Queue paste shortcut subtitle")
                        ) {
                            CursorAssistantCustomShortcutRecorderView(binding: $queuePasteShortcut, target: .queuePaste)
                        }
                        .onChange(of: queuePasteShortcut) { _, newValue in
                            DeckUserDefaults.queuePasteShortcut = newValue
                        }

                        SettingsShortcutsRow(shortcuts: [
                            ("⌥Q", NSLocalizedString("开启/退出", comment: "Queue mode: toggle")),
                            (quickPasteNumberShortcutText, NSLocalizedString("选择/取消", comment: "Queue mode: select")),
                            (queuePasteShortcut.isEmpty ? NSLocalizedString("已关闭", comment: "Queue paste shortcut disabled") : queuePasteShortcut.displayString,
                             NSLocalizedString("依次粘贴", comment: "Queue mode: sequential paste"))
                        ])
                        SettingsHintRow(queueQuickSelectHintText)
                        SettingsHintRow(NSLocalizedString("在队列模式下可批量选择多条记录，按顺序粘贴到任意应用。", comment: "Queue mode hint"), showDivider: false)
                    }
                }
            }
        }
    }
}
