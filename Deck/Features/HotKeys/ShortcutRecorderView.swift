// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct ShortcutRecorderView: View {
    private let hotKeyId: String
    private let onShortcutChanged: (() -> Void)?
    
    @State private var shortcut: KeyboardShortcut
    @State private var isRecording: Bool = false
    @State private var recordingToken: UUID?
    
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
        isRecording = true
        recordingToken = HotKeyManager.shared.beginShortcutRecordingSession {
            stopRecording()
        }
        installEventHandler()
    }

    private func stopRecording() {
        guard isRecording else { return }
        isRecording = false
        let token = recordingToken
        recordingToken = nil
        uninstallEventHandler()
        HotKeyManager.shared.endShortcutRecordingSession(token: token)
    }

    private func clearShortcut() {
        shortcut = .empty
        value = .empty
        HotKeyManager.shared.deleteHotKey(key: hotKeyId)
        onShortcutChanged?()
    }
    
    private var handlerKey: String {
        "shortcutRecorder.\(hotKeyId)"
    }

    private func installEventHandler() {
        EventDispatcher.shared.registerHandler(
            matching: .keyDown,
            key: handlerKey,
            priority: 1000
        ) { [self] event in
            return handleKeyEvent(event)
        }
    }
    
    private func uninstallEventHandler() {
        EventDispatcher.shared.unregisterHandler(handlerKey)
    }
    
    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard SettingsWindowController.shared.ownsEventWindow(event.window) || WelcomeWindowController.shared.ownsEventWindow(event.window) else {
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
