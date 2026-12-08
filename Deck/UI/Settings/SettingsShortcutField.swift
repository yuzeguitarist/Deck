// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Controls of the settings window: switches, buttons, fields, copy buttons, keycaps and the shortcut recorder.

import AppKit
import SwiftUI

enum SettingsKeySymbols {
    /// Apple's order: ⌃ ⌥ ⇧ ⌘
    static let modifierOrder: [(NSEvent.ModifierFlags, String)] = [
        (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")
    ]

    static func symbols(modifiers: NSEvent.ModifierFlags, key: String) -> [String] {
        modifierOrder.compactMap { modifiers.contains($0.0) ? $0.1 : nil } + (key.isEmpty ? [] : [key])
    }
}

/// A key on a light grey keycap.
struct SettingsKeycap: View {
    let symbol: String
    var size: CGFloat = 13

    var body: some View {
        Text(symbol)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(SettingsColors.textPrimary)
            .padding(.horizontal, size * 0.5)
            .frame(minWidth: size * 1.9, minHeight: size * 1.75)
            .background {
                RoundedRectangle(cornerRadius: size * 0.38, style: .continuous)
                    .fill(Color(light: "E4E4E7", dark: "4A4A4F"))
                    .shadow(color: .black.opacity(0.10), radius: 0, y: 1)
            }
    }
}

/// An outlined small key, for Esc and ↵ in hint text.
private struct SettingsKeyHint: View {
    let symbol: String

    var body: some View {
        Text(symbol)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(SettingsColors.textSecondary)
            .padding(.horizontal, 4)
            .frame(minWidth: 20, minHeight: 18)
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(SettingsColors.textTertiary, lineWidth: 1)
            }
    }
}

/// Shortcut recorder: the current combination (e.g. "⌘ P") in a grey capsule, with a square
/// reset or clear button beside it. While recording, the capsule gets an outline and a glass
/// bubble above it shows the modifier keys held. Parsing, conflicts and saving are the caller's.
struct SettingsShortcutField: View {
    let modifiers: NSEvent.ModifierFlags
    let key: String
    let isRecording: Bool
    let placeholder: String
    /// Name of the feature, shown at the bottom of the bubble
    var title: String = ""
    /// No button when nil
    let clearSystemImage: String?
    var clearDisabled = false
    let onStart: () -> Void
    let onCancel: () -> Void
    let onClear: () -> Void

    @State private var liveModifiers: NSEvent.ModifierFlags = []
    @State private var flagsMonitor: Any?
    @State private var isHovered = false

    private var isEmpty: Bool { key.isEmpty && modifiers.isEmpty }

    var body: some View {
        HStack(spacing: 6) {
            pill
            if let clearSystemImage, !isEmpty {
                SettingsIconButton(systemName: clearSystemImage, help: clearHelp, size: SettingsMetrics.controlHeight) {
                    onClear()
                }
                .disabled(clearDisabled || isRecording)
                .opacity(clearDisabled ? 0.4 : 1)
            }
        }
        .onChange(of: isRecording) { _, recording in
            if recording { startMonitoringModifiers() } else { stopMonitoringModifiers() }
        }
        .onDisappear {
            stopMonitoringModifiers()
        }
    }

    private var clearHelp: String {
        clearSystemImage == "arrow.counterclockwise"
            ? NSLocalizedString("恢复默认", comment: "Restore default shortcut")
            : NSLocalizedString("清除", comment: "Clear shortcut")
    }

    private var pill: some View {
        Group {
            if isRecording, !liveModifiers.isEmpty {
                Text(SettingsKeySymbols.symbols(modifiers: liveModifiers, key: "").joined(separator: " "))
                    .foregroundStyle(SettingsColors.textPrimary)
            } else if isRecording, isEmpty {
                Text(NSLocalizedString("按下快捷键...", comment: "Press shortcut"))
                    .foregroundStyle(SettingsColors.textSecondary)
            } else if isEmpty {
                Text(placeholder)
                    .foregroundStyle(SettingsColors.textSecondary)
            } else {
                Text(SettingsKeySymbols.symbols(modifiers: modifiers, key: key).joined(separator: " "))
                    .foregroundStyle(SettingsColors.textPrimary)
            }
        }
        .font(.system(size: SettingsMetrics.titleFontSize, weight: .medium))
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(minWidth: 72, minHeight: SettingsMetrics.controlHeight)
        .background {
            RoundedRectangle(cornerRadius: SettingsMetrics.controlRadius, style: .continuous)
                .fill(isHovered && !isRecording ? SettingsColors.controlPressed : SettingsColors.surfaceVariant)
        }
        .overlay {
            RoundedRectangle(cornerRadius: SettingsMetrics.controlRadius, style: .continuous)
                .strokeBorder(SettingsColors.textPrimary.opacity(isRecording ? 0.4 : 0), lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: SettingsMetrics.controlRadius, style: .continuous))
        .onTapGesture {
            if !isRecording { onStart() }
        }
        .onHover { isHovered = $0 }
        .fixedSize()
        .popover(
            isPresented: Binding(
                get: { isRecording },
                set: { presented in
                    if !presented, isRecording { onCancel() }
                }
            ),
            arrowEdge: .top
        ) {
            SettingsShortcutPopover(
                keys: liveModifiers.isEmpty
                    ? SettingsKeySymbols.symbols(modifiers: modifiers, key: key)
                    : SettingsKeySymbols.symbols(modifiers: liveModifiers, key: ""),
                hasShortcut: !isEmpty,
                title: title
            )
        }
    }

    private func startMonitoringModifiers() {
        stopMonitoringModifiers()
        let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        let binding = $liveModifiers
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            binding.wrappedValue = event.modifierFlags.intersection(relevant)
            return event
        }
    }

    private func stopMonitoringModifiers() {
        if let flagsMonitor {
            NSEvent.removeMonitor(flagsMonitor)
        }
        flagsMonitor = nil
        liveModifiers = []
    }
}

/// The recording bubble: a hint on top, the keys in the middle, the feature and Esc/↵ at the bottom.
private struct SettingsShortcutPopover: View {
    let keys: [String]
    let hasShortcut: Bool
    let title: String

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                if hasShortcut {
                    // The key is drawn as one, wherever the language puts it.
                    let hint = NSLocalizedString("按 ⌫ 可删除", comment: "Shortcut popover: how to remove the shortcut. Keep the symbol ⌫.")
                        .components(separatedBy: "⌫").map { $0.trimmingCharacters(in: .whitespaces) }
                    HStack(spacing: 4) {
                        if let before = hint.first, !before.isEmpty { Text(before) }
                        SettingsKeyHint(symbol: "⌫")
                        if hint.count > 1, let after = hint.last, !after.isEmpty { Text(after) }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textSecondary)
                }

                HStack(spacing: 6) {
                    if keys.isEmpty {
                        SettingsKeycap(symbol: "…")
                    } else {
                        ForEach(Array(keys.enumerated()), id: \.offset) { _, symbol in
                            SettingsKeycap(symbol: symbol)
                        }
                    }
                }

                Text(NSLocalizedString("按下快捷键...", comment: "Press shortcut"))
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textTertiary)
            }
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)

            Rectangle()
                .fill(SettingsColors.divider)
                .frame(height: 1)

            HStack(spacing: 6) {
                AppIconView(size: 15)
                Text(title.isEmpty ? "Deck" : title)
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(NSLocalizedString("关闭", comment: "Close"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(SettingsColors.textSecondary)
                SettingsKeyHint(symbol: "Esc")
                Text(NSLocalizedString("或", comment: "Shortcut popover: or"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(SettingsColors.textSecondary)
                SettingsKeyHint(symbol: "↵")
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
        }
        .frame(width: 300)
    }
}
