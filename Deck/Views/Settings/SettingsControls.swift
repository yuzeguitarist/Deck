// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Controls of the settings window: switches, buttons, fields, copy buttons, keycaps and the shortcut recorder.

import AppKit
import Combine
import SwiftUI

// MARK: - Switch

struct SettingsSwitch: View {
    @Binding var isOn: Bool

    var body: some View {
        Toggle("", isOn: $isOn)
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
    }
}

// MARK: - Buttons

/// Buttons of the settings window: a grey plate by default, black or white for the main action,
/// red text for actions that remove something. Never the system blue.
struct SettingsButtonStyle: ButtonStyle {
    enum Role {
        case secondary
        case primary
        case destructive
    }

    var role: Role = .secondary

    func makeBody(configuration: Configuration) -> some View {
        SettingsButtonBody(configuration: configuration, role: role)
    }

    private struct SettingsButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let role: Role
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: SettingsMetrics.titleFontSize, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(foreground)
                .padding(.horizontal, 12)
                .frame(height: SettingsMetrics.controlHeight)
                .background {
                    RoundedRectangle(cornerRadius: SettingsMetrics.controlRadius, style: .continuous)
                        .fill(fill)
                }
                .opacity(configuration.isPressed ? 0.75 : 1)
                .contentShape(RoundedRectangle(cornerRadius: SettingsMetrics.controlRadius, style: .continuous))
                .onHover { isHovered = $0 }
        }

        private var foreground: Color {
            guard isEnabled else { return SettingsColors.textTertiary }
            switch role {
            case .primary: return Color(light: "FFFFFF", dark: "1C1C1E")
            case .secondary: return SettingsColors.textPrimary
            case .destructive: return SettingsColors.danger
            }
        }

        private var fill: Color {
            switch role {
            case .primary:
                return isEnabled ? SettingsColors.accentButton : SettingsColors.surfaceVariant
            case .secondary, .destructive:
                return isHovered && isEnabled ? SettingsColors.controlPressed : SettingsColors.surfaceVariant
            }
        }
    }
}

/// No fill until the pointer is over it. For text controls at the end of a row.
struct SettingsQuietButtonStyle: ButtonStyle {
    static let horizontalPadding: CGFloat = 8
    static let height: CGFloat = 24
    static let cornerRadius: CGFloat = 6

    var isActive = false

    func makeBody(configuration: Configuration) -> some View {
        SettingsQuietButtonBody(configuration: configuration, isActive: isActive)
    }

    private struct SettingsQuietButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let isActive: Bool
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: SettingsMetrics.titleFontSize))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(SettingsColors.textPrimary)
                .padding(.horizontal, SettingsQuietButtonStyle.horizontalPadding)
                .frame(height: SettingsQuietButtonStyle.height)
                .background {
                    RoundedRectangle(cornerRadius: SettingsQuietButtonStyle.cornerRadius, style: .continuous)
                        .fill(configuration.isPressed || isActive ? SettingsColors.controlPressed : (isHovered ? SettingsColors.controlHover : .clear))
                }
                .contentShape(RoundedRectangle(cornerRadius: SettingsQuietButtonStyle.cornerRadius, style: .continuous))
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { isHovered = $0 }
        }
    }
}

/// A small square symbol button, beside a section title or at the end of a row.
struct SettingsIconButton: View {
    let systemName: String
    let help: String
    var size: CGFloat = 24
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(SettingsColors.textSecondary)
                .frame(width: size, height: size)
                .background {
                    RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                        .fill(isHovered ? SettingsColors.controlHover : .clear)
                }
                .contentShape(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .onHover { isHovered = $0 }
    }
}

/// Copies a value and shows a check for a moment.
struct SettingsCopyButton: View {
    let value: String
    var help = NSLocalizedString("复制", comment: "Copy command")
    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        SettingsIconButton(systemName: copied ? "checkmark" : "doc.on.doc", help: help) {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(value, forType: .string)
            copied = true
            resetTask?.cancel()
            resetTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled else { return }
                copied = false
            }
        }
        .onDisappear { resetTask?.cancel() }
    }
}

// MARK: - Fields

/// Grey rounded field around text inputs.
private struct SettingsFieldChrome: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .frame(height: SettingsMetrics.controlHeight)
            .background {
                RoundedRectangle(cornerRadius: SettingsMetrics.controlRadius, style: .continuous)
                    .fill(SettingsColors.surfaceVariant)
            }
    }
}

/// A text field with no focus ring (the caret shows focus).
struct SettingsTextField: View {
    let placeholder: String
    @Binding var text: String
    var monospaced = false
    var alignment: NSTextAlignment = .natural
    var onSubmit: (() -> Void)?

    var body: some View {
        SettingsPlainTextField(
            placeholder: placeholder,
            text: $text,
            isSecure: false,
            monospaced: monospaced,
            alignment: alignment,
            onSubmit: onSubmit
        )
        .modifier(SettingsFieldChrome())
    }
}

/// A password field with no focus ring.
struct SettingsSecureField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: (() -> Void)?

    var body: some View {
        SettingsPlainTextField(
            placeholder: placeholder,
            text: $text,
            isSecure: true,
            monospaced: false,
            alignment: .natural,
            onSubmit: onSubmit
        )
        .modifier(SettingsFieldChrome())
    }
}

private struct SettingsPlainTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let isSecure: Bool
    let monospaced: Bool
    let alignment: NSTextAlignment
    let onSubmit: (() -> Void)?

    func makeNSView(context: Context) -> NSTextField {
        let textField = isSecure ? NSSecureTextField() : NSTextField()
        textField.placeholderString = placeholder
        textField.stringValue = text
        textField.delegate = context.coordinator
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = monospaced
            ? .monospacedSystemFont(ofSize: SettingsMetrics.titleFontSize, weight: .regular)
            : .systemFont(ofSize: SettingsMetrics.titleFontSize)
        textField.textColor = .labelColor
        textField.alignment = alignment
        textField.lineBreakMode = .byTruncatingTail
        textField.cell?.usesSingleLineMode = true
        textField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return textField
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SettingsPlainTextField

        init(_ parent: SettingsPlainTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            if let textField = obj.object as? NSTextField {
                parent.text = textField.stringValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)), let onSubmit = parent.onSubmit else {
                return false
            }
            onSubmit()
            return true
        }
    }
}

/// A number field with no focus ring.
struct SettingsNumberField: View {
    @Binding var value: Int

    var body: some View {
        SettingsPlainNumberField(value: $value)
            .modifier(SettingsFieldChrome())
    }
}

private struct SettingsPlainNumberField: NSViewRepresentable {
    @Binding var value: Int

    func makeNSView(context: Context) -> NSTextField {
        let textField = NSTextField()
        textField.stringValue = "\(value)"
        textField.delegate = context.coordinator
        textField.isBordered = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = .monospacedDigitSystemFont(ofSize: SettingsMetrics.titleFontSize, weight: .regular)
        textField.textColor = .labelColor
        textField.alignment = .center
        return textField
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != "\(value)" {
            nsView.stringValue = "\(value)"
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SettingsPlainNumberField

        init(_ parent: SettingsPlainNumberField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            if let textField = obj.object as? NSTextField,
               let intValue = Int(textField.stringValue) {
                parent.value = intValue
            }
        }
    }
}

/// A command in monospaced type with a copy button, for terminal instructions.
struct SettingsCommandRow: View {
    let command: String
    var subtitle: String?
    var showDivider = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: SettingsMetrics.rowSpacing) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(command)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(SettingsColors.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: SettingsMetrics.subtitleFontSize))
                            .foregroundStyle(SettingsColors.textSecondary)
                    }
                }
                Spacer(minLength: SettingsMetrics.rowSpacing)
                SettingsCopyButton(value: command)
            }
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
            .frame(minHeight: SettingsMetrics.rowMinHeight)

            if showDivider {
                SettingsDivider()
            }
        }
    }
}

// MARK: - Shortcuts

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
                    HStack(spacing: 4) {
                        Text(NSLocalizedString("按", comment: "Shortcut popover: text before the delete key"))
                        SettingsKeyHint(symbol: "⌫")
                        Text(NSLocalizedString("可删除", comment: "Shortcut popover: text after the delete key"))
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
