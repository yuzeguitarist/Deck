// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

// MARK: - Cursor Assistant Custom Shortcut Recorder

struct CursorAssistantCustomShortcutRecorderView: View {
    @State private var shortcut: KeyboardShortcut
    @State private var isRecording = false
    @State private var recordingToken: UUID?

    @Binding var value: KeyboardShortcut
    private let target: ShortcutRecorderTarget

    init(binding: Binding<KeyboardShortcut>, target: ShortcutRecorderTarget = .cursorAssistantCustom) {
        self.target = target
        let saved = binding.wrappedValue
        _shortcut = State(initialValue: saved)
        _value = binding
    }

    var body: some View {
        SettingsShortcutField(
            modifiers: shortcut.modifiers,
            key: shortcut.displayKey,
            isRecording: isRecording,
            placeholder: NSLocalizedString("点击录制", comment: "Click to record shortcut"),
            title: target.displayName,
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

    private var handlerKey: String {
        target == .queuePaste ? "queuePasteShortcutRecorder" : "cursorAssistantCustomShortcutRecorder"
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
            clearShortcut()
            return nil
        case .shortcut(let recorded):
            candidate = recorded
        }

        if let message = ShortcutConflictValidator.validate(candidate, for: target) {
            stopRecording()
            showShortcutAlert(
                title: NSLocalizedString("快捷键冲突", comment: "Shortcut conflict alert title"),
                message: message
            )
            return nil
        }

        shortcut = candidate

        stopRecording()
        return nil
    }
}
