// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct TypingPasteShortcutRecorderView: View {
    private let defaultShortcut: KeyboardShortcut
    private let onShortcutChanged: ((KeyboardShortcut) -> Void)?

    @State private var shortcut: KeyboardShortcut
    @State private var isRecording: Bool = false
    @State private var recordingToken: UUID?

    @Binding var value: KeyboardShortcut

    init(
        binding: Binding<KeyboardShortcut>,
        defaultShortcut: KeyboardShortcut,
        onShortcutChanged: ((KeyboardShortcut) -> Void)? = nil
    ) {
        self.defaultShortcut = defaultShortcut
        self.onShortcutChanged = onShortcutChanged

        let saved = binding.wrappedValue
        let initial = saved.isEmpty ? defaultShortcut : saved
        _shortcut = State(initialValue: initial)
        _value = binding
    }

    var body: some View {
        SettingsShortcutField(
            modifiers: shortcut.modifiers,
            key: shortcut.displayKey,
            isRecording: isRecording,
            placeholder: defaultShortcut.displayString,
            title: ShortcutRecorderTarget.typingPaste.displayName,
            clearSystemImage: "arrow.counterclockwise",
            clearDisabled: shortcut == defaultShortcut,
            onStart: startRecording,
            onCancel: stopRecording,
            onClear: resetToDefault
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

    private func resetToDefault() {
        if let message = ShortcutConflictValidator.validate(defaultShortcut, for: .typingPaste) {
            showShortcutAlert(
                title: NSLocalizedString("快捷键冲突", comment: "Shortcut conflict alert title"),
                message: message
            )
            return
        }

        shortcut = defaultShortcut
        saveShortcut()
    }

    private func installEventHandler() {
        EventDispatcher.shared.registerHandler(
            matching: .keyDown,
            key: "typingPasteShortcutRecorder",
            priority: 1000
        ) { [self] event in
            return handleKeyEvent(event)
        }
    }

    private func uninstallEventHandler() {
        EventDispatcher.shared.unregisterHandler("typingPasteShortcutRecorder")
    }

    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard SettingsWindowController.shared.ownsEventWindow(event.window) else {
            return event
        }
        guard isRecording else { return event }

        let candidate: KeyboardShortcut
        switch KeyboardShortcut.Recording(event) {
        case .ignore:
            return event
        case .cancel:
            stopRecording()
            return nil
        case .clear:
            stopRecording()
            resetToDefault()
            return nil
        case .shortcut(let recorded):
            candidate = recorded
        }

        if let message = ShortcutConflictValidator.validate(candidate, for: .typingPaste) {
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
        guard !shortcut.isEmpty else { return }
        onShortcutChanged?(shortcut)
    }
}
