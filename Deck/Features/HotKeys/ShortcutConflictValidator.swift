// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum ShortcutRecorderTarget: Equatable {
    case globalHotKey(String)
    case typingPaste
    case queuePaste
    case cursorAssistantCustom

    var displayName: String {
        switch self {
        case .globalHotKey(let key):
            switch key {
            case "app_launch":
                return NSLocalizedString("显示/隐藏 Deck", comment: "Shortcut target: show or hide Deck")
            case "ai_chat":
                return NSLocalizedString("AI 聊天窗口", comment: "Shortcut target: AI chat window")
            case "paste_stack":
                return NSLocalizedString("粘贴栈", comment: "Shortcut target: Paste Stack")
            default:
                return key
            }
        case .typingPaste:
            return NSLocalizedString("以键入方式粘贴", comment: "Shortcut target: typing paste")
        case .queuePaste:
            return NSLocalizedString("队列模式的依次粘贴", comment: "Reserved queue paste action")
        case .cursorAssistantCustom:
            return NSLocalizedString("光标助手自定义触发键", comment: "Shortcut target: cursor assistant custom shortcut")
        }
    }
}

enum ShortcutConflictValidator {
    static func validate(_ shortcut: KeyboardShortcut, for target: ShortcutRecorderTarget) -> String? {
        guard !shortcut.isEmpty else { return nil }

        let normalizedModifiers = shortcut.modifiers.intersection([.command, .option, .control, .shift])
        let commandCKeyCode = KeyCode.virtualKeyCode(
            forASCIILetter: "c",
            modifierKeyState: KeyCode.commandModifierKeyState,
            fallback: KeyCode.c
        )
        let commandVKeyCode = KeyCode.virtualKeyCode(
            forASCIILetter: "v",
            modifierKeyState: KeyCode.commandModifierKeyState,
            fallback: KeyCode.v
        )
        let commandQKeyCode = KeyCode.virtualKeyCode(
            forASCIILetter: "q",
            modifierKeyState: KeyCode.commandModifierKeyState,
            fallback: KeyCode.q
        )

        if target == .globalHotKey("paste_stack") || target == .typingPaste {
            if shortcut.keyCode == commandCKeyCode && normalizedModifiers == .command {
                return String(
                    format: NSLocalizedString("“%@” 已保留给 %@，请选择其他快捷键。", comment: "Shortcut conflict with reserved system Copy"),
                    shortcut.displayString,
                    NSLocalizedString("复制", comment: "Reserved action: Copy")
                )
            }
            if shortcut.keyCode == commandVKeyCode && normalizedModifiers == .command {
                return String(
                    format: NSLocalizedString("“%@” 已保留给 %@，请选择其他快捷键。", comment: "Shortcut conflict with reserved system Paste"),
                    shortcut.displayString,
                    NSLocalizedString("粘贴", comment: "Reserved action: Paste")
                )
            }
        }

        if target == .globalHotKey("paste_stack"),
           shortcut.keyCode == commandQKeyCode && normalizedModifiers == .command {
            return String(
                format: NSLocalizedString("“%@” 已保留给 %@，请选择其他快捷键。", comment: "Shortcut conflict with reserved Quit Deck"),
                shortcut.displayString,
                NSLocalizedString("退出 Deck", comment: "Reserved action: Quit Deck")
            )
        }

        if (target == .globalHotKey("paste_stack") || target == .queuePaste || target == .typingPaste),
           shortcut.keyCode == commandVKeyCode && normalizedModifiers == [.command, .option, .shift] {
            return String(
                format: NSLocalizedString("“%@” 已保留给 %@，请选择其他快捷键。", comment: "Shortcut conflict with reserved Paste Stack plain-text paste"),
                shortcut.displayString,
                NSLocalizedString("以纯文本粘贴", comment: "Reserved action: Paste as Plain Text")
            )
        }

        if target != .queuePaste, DeckUserDefaults.queuePasteShortcut == shortcut {
            return String(
                format: NSLocalizedString("“%@” 已用于 %@，可在「快捷键 › 队列模式」中修改或清空后再设置。", comment: "Shortcut conflict with queue paste shortcut"),
                shortcut.displayString,
                ShortcutRecorderTarget.queuePaste.displayName
            )
        }

        for info in HotKeyManager.shared.getAllHotKeys() where info.isEnabled {
            let owner = ShortcutRecorderTarget.globalHotKey(info.key)
            guard owner != target else { continue }
            guard info.shortcut == shortcut else { continue }

            return String(
                format: NSLocalizedString("“%@” 已用于 %@，请选择其他快捷键。", comment: "Shortcut conflict with another feature"),
                shortcut.displayString,
                owner.displayName
            )
        }

        if target != .typingPaste {
            let typingPasteShortcut = DeckUserDefaults.typingPasteShortcut
            let effectiveTypingPasteShortcut = typingPasteShortcut.isEmpty ? KeyboardShortcut.defaultTypingPaste : typingPasteShortcut
            if effectiveTypingPasteShortcut == shortcut {
                return String(
                    format: NSLocalizedString("“%@” 已用于 %@，请选择其他快捷键。", comment: "Shortcut conflict with another feature"),
                    shortcut.displayString,
                    ShortcutRecorderTarget.typingPaste.displayName
                )
            }
        }

        if target != .cursorAssistantCustom {
            let cursorAssistantShortcut = DeckUserDefaults.cursorAssistantCustomShortcut
            if !cursorAssistantShortcut.isEmpty, cursorAssistantShortcut == shortcut {
                return String(
                    format: NSLocalizedString("“%@” 已用于 %@，请选择其他快捷键。", comment: "Shortcut conflict with another feature"),
                    shortcut.displayString,
                    ShortcutRecorderTarget.cursorAssistantCustom.displayName
                )
            }
        }

        return nil
    }
}

func showShortcutAlert(title: String, message: String) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: NSLocalizedString("确定", comment: "Shortcut alert confirm button"))
    alert.runModal()
}
