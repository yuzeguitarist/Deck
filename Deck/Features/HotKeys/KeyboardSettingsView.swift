// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
    @State private var pasteStackShortcut: KeyboardShortcut = HotKeyManager.shared.getHotKey(key: "paste_stack")?.shortcut ?? .empty
    @State private var pasteStackInterceptsCommandV = DeckUserDefaults.pasteStackInterceptsCommandV
    @State private var hasAccessibilityPermission = AccessibilityPermission.isGranted
    @State private var isModifierListeningBlocked = HotKeyManager.shared.isModifierListeningBlocked
    @State private var queuePasteShortcut = DeckUserDefaults.queuePasteShortcut
    @State private var quickPasteNumberModifier = DeckUserDefaults.quickPasteNumberModifier
    @State private var queueQuickSelectAnchor = DeckUserDefaults.queueQuickSelectAnchor

    /// The double taps need no permission as a rule, so there is only something to say when they do not arrive.
    private func modifierSubtitle(enabled: Bool) -> String? {
        guard enabled, isModifierListeningBlocked else { return nil }
        return hasAccessibilityPermission ? InputMonitoringPermission.instruction : AccessibilityPermission.instruction
    }

    private var pasteStackSubtitle: String {
        let base = NSLocalizedString("边复制边收集，按顺序粘贴", comment: "Paste Stack shortcut subtitle")
        guard !hasAccessibilityPermission else { return base }
        return "\(base)\n\(AccessibilityPermission.requirement)"
    }

    private var typingPasteShortcutText: String {
        let display = typingPasteShortcut.displayString
        return display.isEmpty ? KeyboardShortcut.defaultTypingPaste.displayString : display
    }

    private var typingPasteHintText: String {
        String(
            format: NSLocalizedString("按 %@ 以键入剪贴板内容，适用于不允许粘贴的文本栏。", comment: "Typing paste shortcut hint"),
            typingPasteShortcutText
        )
    }

    private var queueQuickSelectHintText: String {
        switch queueQuickSelectAnchor {
        case .leftmost:
            return String(
                format: NSLocalizedString("%@1 选择最左侧的卡片，%@2 选择下一张。", comment: "Queue quick select hint: leftmost anchor"),
                quickPasteNumberModifier.symbol,
                quickPasteNumberModifier.symbol
            )
        case .focused:
            return String(
                format: NSLocalizedString("%@1 选择当前卡片，%@2 选择右侧的下一张。", comment: "Queue quick select hint: focused anchor"),
                quickPasteNumberModifier.symbol,
                quickPasteNumberModifier.symbol
            )
        }
    }

    /// Moving and the panel on the left, what is done with items on the right.
    private var panelKeys: [[SettingsKeyReference]] {
        [
            [
                .init(title: NSLocalizedString("移动所选项", comment: "Navigate"), keys: ["↑↓←→"]),
                .init(title: NSLocalizedString("下一项/上一项", comment: "Emacs next previous"), keys: ["⌃N", "⌃P"]),
                .init(title: NSLocalizedString("横版模式右移/左移", comment: "Emacs forward backward for horizontal layout"), keys: ["⌃F", "⌃B"]),
                .init(title: NSLocalizedString("扩大选择", comment: "Shortcuts: extend the selection to more items"), keys: ["⇧", "↑↓←→"]),
                .init(title: NSLocalizedString("全选", comment: "Shortcuts: select all items"), keys: ["⌘A"]),
                .init(title: NSLocalizedString("保持面板打开", comment: "Keep the panel open while other apps are used"), keys: ["⌥P"]),
                .init(title: NSLocalizedString("关闭", comment: "Close"), keys: ["Esc"]),
            ],
            [
                .init(title: NSLocalizedString("粘贴", comment: "Paste"), keys: ["↩"]),
                .init(title: NSLocalizedString("以纯文本粘贴", comment: "Paste as plain text"), keys: ["⇧↩"]),
                .init(title: NSLocalizedString("粘贴第 1 至 9 项", comment: "Shortcuts: paste one of the first nine items"), keys: [quickPasteNumberModifier.symbol + "1–9"]),
                .init(title: NSLocalizedString("复制", comment: "Copy"), keys: ["⌘C"]),
                .init(title: NSLocalizedString("编辑文本", comment: "Shortcuts: edit the text of an item"), keys: ["⌘E"]),
                .init(title: NSLocalizedString("在默认 App 中打开", comment: "Shortcuts: open an item in the default app"), keys: ["⌘O"]),
                .init(title: NSLocalizedString("删除", comment: "Delete"), keys: ["⌫"]),
            ],
        ]
    }

    var body: some View {
        SettingsPage {
            SettingsSection(NSLocalizedString("全局快捷键", comment: "Settings section: Global Shortcuts")) {
                SettingsRow(title: NSLocalizedString("显示/隐藏 Deck", comment: "Show/Hide Deck")) {
                    ShortcutRecorderView("app_launch", binding: $currentShortcut)
                }

                SettingsToggleRow(
                    title: NSLocalizedString("连按两下 Option 键", comment: "Double tap Option"),
                    subtitle: modifierSubtitle(enabled: doubleOptionToggle),
                    isOn: $doubleOptionToggle
                )
                .onChange(of: doubleOptionToggle) { _, newValue in
                    DeckUserDefaults.doubleOptionToToggle = newValue
                    HotKeyManager.shared.updateModifierTapEnabled(newValue)
                }

                SettingsToggleRow(
                    title: NSLocalizedString("连按两下 Command 键", comment: "Double tap Command"),
                    subtitle: modifierSubtitle(enabled: doubleCommandToggle),
                    isOn: $doubleCommandToggle,
                    showDivider: false
                )
                .onChange(of: doubleCommandToggle) { _, newValue in
                    DeckUserDefaults.doubleCommandToToggle = newValue
                    HotKeyManager.shared.updateCommandModifierTapEnabled(newValue)
                }
            }

            SettingsSection(NSLocalizedString("在面板中", comment: "Settings section: keys that work in the panel")) {
                SettingsPickerRow(
                    title: NSLocalizedString("快速粘贴修饰键", comment: "Main panel quick paste modifier title"),
                    selection: $quickPasteNumberModifier,
                    options: QuickPasteNumberModifier.allCases.map { ($0, $0.displayName) }
                )
                .onChange(of: quickPasteNumberModifier) { _, newValue in
                    DeckUserDefaults.quickPasteNumberModifier = newValue
                }

                SettingsKeysGrid(columns: panelKeys)
            }

            SettingsSection(
                NSLocalizedString("以键入方式粘贴", comment: "Typing paste setting title"),
                footer: typingPasteEnabled ? typingPasteHintText : nil
            ) {
                SettingsToggleRow(
                    title: NSLocalizedString("以键入方式粘贴", comment: "Paste by typing"),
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
                footer: NSLocalizedString("在面板中挑选多条记录，或通过粘贴栈边复制边收集。粘贴栈推荐快捷键：⌃⌘C（低冲突）或 ⇧⌘C。", comment: "Queue mode and Paste Stack hint")
            ) {
                SettingsRow(
                    title: NSLocalizedString("粘贴栈", comment: "Paste Stack shortcut title"),
                    subtitle: pasteStackSubtitle
                ) {
                    ShortcutRecorderView("paste_stack", binding: $pasteStackShortcut)
                        .accessibilityIdentifier("paste-stack-shortcut-recorder")
                }

                SettingsToggleRow(
                    title: NSLocalizedString("打开粘贴栈时使用 ⌘V 粘贴", comment: "Use Cmd+V while Paste Stack is open"),
                    subtitle: NSLocalizedString("按 ⌥⇧⌘V 以纯文本粘贴。关闭后，改用下方的「按顺序粘贴」快捷键。", comment: "Use Cmd+V while Paste Stack is open subtitle"),
                    isOn: $pasteStackInterceptsCommandV
                )
                .onChange(of: pasteStackInterceptsCommandV) { _, newValue in
                    DeckUserDefaults.pasteStackInterceptsCommandV = newValue
                }

                SettingsKeysRow(title: NSLocalizedString("打开或关闭", comment: "Queue mode: toggle"), keys: ["⌥Q"])
                SettingsKeysRow(
                    title: NSLocalizedString("选择/取消", comment: "Queue mode: select"),
                    keys: [quickPasteNumberModifier.symbol + "1–9"]
                )

                SettingsPickerRow(
                    title: NSLocalizedString("编号起点", comment: "Queue mode quick select anchor title"),
                    subtitle: queueQuickSelectHintText,
                    selection: $queueQuickSelectAnchor,
                    options: QueueQuickSelectAnchor.allCases.map { ($0, $0.displayName) }
                )
                .onChange(of: queueQuickSelectAnchor) { _, newValue in
                    DeckUserDefaults.queueQuickSelectAnchor = newValue
                }

                SettingsRow(
                    title: NSLocalizedString("按顺序粘贴", comment: "Queue paste shortcut title"),
                    subtitle: NSLocalizedString("若要停用，请清除快捷键", comment: "Queue paste shortcut subtitle"),
                    showDivider: false
                ) {
                    CursorAssistantCustomShortcutRecorderView(binding: $queuePasteShortcut, target: .queuePaste)
                        .accessibilityIdentifier("queue-paste-shortcut-recorder")
                }
                .onChange(of: queuePasteShortcut) { _, newValue in
                    DeckUserDefaults.queuePasteShortcut = newValue
                }
            }

            SettingsSection(NSLocalizedString("Vim 模式", comment: "Settings section: Vim Mode")) {
                SettingsToggleRow(
                    title: NSLocalizedString("启用 Vim 风格导航", comment: "Enable Vim navigation"),
                    subtitle: NSLocalizedString("使用 H、J、K 和 L 键浏览面板", comment: "Vim navigation subtitle"),
                    isOn: $vimEnabled,
                    showDivider: vimEnabled
                )
                .onChange(of: vimEnabled) { _, newValue in
                    DeckUserDefaults.vimNavigationEnabled = newValue
                }

                if vimEnabled {
                    SettingsToggleRow(
                        title: NSLocalizedString("默认进入插入模式", comment: "Vim: Start in insert mode"),
                        subtitle: NSLocalizedString("打开面板后即可输入以搜索。按 Esc 键返回普通模式。", comment: "Vim insert mode description"),
                        isOn: $vimStartInInsertMode
                    )
                    .onChange(of: vimStartInInsertMode) { _, newValue in
                        DeckUserDefaults.vimStartInInsertMode = newValue
                    }

                    SettingsPickerRow(
                        title: NSLocalizedString("j/k 竖版导航方向", comment: "Vim vertical direction setting title"),
                        subtitle: NSLocalizedString("仅适用于竖版布局", comment: "Vim vertical direction setting subtitle"),
                        selection: $vimVerticalDirection,
                        options: [
                            (.jDownKUp, NSLocalizedString("j↓ k↑", comment: "Vim vertical direction: j down k up")),
                            (.jUpKDown, NSLocalizedString("j↑ k↓", comment: "Vim vertical direction: j up k down"))
                        ]
                    )
                    .onChange(of: vimVerticalDirection) { _, newValue in
                        DeckUserDefaults.vimVerticalDirection = newValue
                    }

                    SettingsKeysRow(title: NSLocalizedString("横版模式向左/向右", comment: "Vim: hl directions"), keys: ["h", "l"])
                    SettingsKeysRow(
                        title: vimVerticalDirection == .jUpKDown
                            ? NSLocalizedString("j 向上/k 向下", comment: "Vim: vertical jk reversed directions")
                            : NSLocalizedString("j 向下/k 向上", comment: "Vim: vertical jk directions"),
                        keys: ["j", "k"]
                    )
                    SettingsKeysRow(title: NSLocalizedString("搜索", comment: "Vim: search"), keys: ["/"])
                    SettingsKeysRow(title: NSLocalizedString("删除", comment: "Vim: delete"), keys: ["x"])
                    SettingsKeysRow(title: NSLocalizedString("复制置顶", comment: "Vim: yank"), keys: ["y"], showDivider: false)
                }
            }
        }
        .onAppear {
            hasAccessibilityPermission = AccessibilityPermission.isGranted
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasAccessibilityPermission = AccessibilityPermission.isGranted
            isModifierListeningBlocked = HotKeyManager.shared.isModifierListeningBlocked
        }
        .onReceive(
            DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.accessibility.api"))
        ) { _ in
            hasAccessibilityPermission = AccessibilityPermission.isGranted
            // TCC propagation can lag slightly behind the distributed notification.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                hasAccessibilityPermission = AccessibilityPermission.isGranted
            }
        }
    }
}
