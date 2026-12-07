// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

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
            default:
                return key
            }
        case .typingPaste:
            return NSLocalizedString("模拟键盘输入粘贴", comment: "Shortcut target: typing paste")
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

struct ShortcutRecorderView: View {
    private let hotKeyId: String
    private let onShortcutChanged: (() -> Void)?
    
    @State private var shortcut: KeyboardShortcut
    @State private var isRecording: Bool = false
    
    @Binding var value: KeyboardShortcut
    
    init(
        _ key: String,
        binding: Binding<KeyboardShortcut>? = nil,
        onShortcutChanged: (() -> Void)? = nil
    ) {
        hotKeyId = key
        self.onShortcutChanged = onShortcutChanged
        
        let saved = HotKeyManager.shared.getHotKey(key: key)?.shortcut ?? .empty
        _shortcut = State(initialValue: saved)
        _value = binding ?? Binding(get: { saved }, set: { _ in })
    }
    
    var body: some View {
        SettingsShortcutField(
            modifiers: shortcut.modifiers,
            key: shortcut.displayKey,
            isRecording: isRecording,
            placeholder: NSLocalizedString("点击录制", comment: "Click to record shortcut"),
            title: ShortcutRecorderTarget.globalHotKey(hotKeyId).displayName,
            clearSystemImage: "xmark",
            onStart: startRecording,
            onCancel: stopRecording,
            onClear: clearShortcut
        )
        .onAppear {
            value = shortcut
        }
        .onDisappear {
            stopRecording()
        }
        .onChange(of: shortcut) { _, newValue in
            value = newValue
        }
    }
    
    // MARK: - Recording
    
    private func startRecording() {
        guard !isRecording else { return }
        HotKeyManager.shared.beginShortcutRecordingSession()
        isRecording = true
        installEventHandler()
    }

    private func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        uninstallEventHandler()
        HotKeyManager.shared.endShortcutRecordingSession()
    }

    private func clearShortcut() {
        shortcut = .empty
        value = .empty
        HotKeyManager.shared.deleteHotKey(key: hotKeyId)
        onShortcutChanged?()
    }
    
    private func installEventHandler() {
        EventDispatcher.shared.registerHandler(
            matching: .keyDown,
            key: "shortcutRecorder",
            priority: 1000
        ) { [self] event in
            return handleKeyEvent(event)
        }
    }
    
    private func uninstallEventHandler() {
        EventDispatcher.shared.unregisterHandler("shortcutRecorder")
    }
    
    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard SettingsWindowController.shared.ownsEventWindow(event.window) else {
            return event
        }
        guard isRecording else { return event }

        let keyCode = event.keyCode

        if keyCode == KeyCode.escape {
            stopRecording()
            return nil
        }

        // Backspace deletes the shortcut, Return ends recording
        let bareModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if bareModifiers.isEmpty, keyCode == KeyCode.delete || keyCode == KeyCode.forwardDelete {
            stopRecording()
            clearShortcut()
            return nil
        }
        if bareModifiers.isEmpty, keyCode == KeyCode.return || keyCode == KeyCode.keypadEnter {
            stopRecording()
            return nil
        }
        
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        
        // Function keys can be used without modifiers
        let isFunctionKey = (0x7A...0x7D).contains(keyCode) ||
            [0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F].contains(keyCode)
        
        // Require at least one modifier for non-function keys
        if modifiers.isEmpty, !isFunctionKey {
            return event
        }
        
        guard let chars = event.charactersIgnoringModifiers, !chars.isEmpty else {
            return event
        }
        
        let displayKey = KeyCode.displayString(for: keyCode, characters: chars)
        let candidate = KeyboardShortcut(
            modifiersRawValue: modifiers.rawValue,
            keyCode: keyCode,
            displayKey: displayKey
        )

        if let message = ShortcutConflictValidator.validate(candidate, for: .globalHotKey(hotKeyId)) {
            stopRecording()
            showShortcutAlert(
                title: NSLocalizedString("快捷键冲突", comment: "Shortcut conflict alert title"),
                message: message
            )
            return nil
        }

        shortcut = candidate
        
        stopRecording()
        saveShortcut()
        return nil
    }
    
    private func saveShortcut() {
        if shortcut.isEmpty {
            HotKeyManager.shared.deleteHotKey(key: hotKeyId)
        } else {
            let previousShortcut = HotKeyManager.shared.getHotKey(key: hotKeyId)?.shortcut ?? .empty
            let result: HotKeyInfo?
            if HotKeyManager.shared.getHotKey(key: hotKeyId) != nil {
                result = HotKeyManager.shared.updateHotKey(key: hotKeyId, shortcut: shortcut, isEnabled: true)
            } else {
                result = HotKeyManager.shared.addHotKey(key: hotKeyId, shortcut: shortcut)
            }

            guard result != nil else {
                shortcut = previousShortcut
                value = previousShortcut
                showShortcutAlert(
                    title: NSLocalizedString("快捷键保存失败", comment: "Shortcut save failed alert title"),
                    message: NSLocalizedString("系统未能注册这个快捷键，请尝试其他组合键。", comment: "Shortcut save failed alert message")
                )
                return
            }

            onShortcutChanged?()
        }
    }
}
