// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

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
        textField.isEnabled = context.environment.isEnabled
        return textField
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.isEnabled != context.environment.isEnabled {
            nsView.isEnabled = context.environment.isEnabled
        }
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
        textField.isEnabled = context.environment.isEnabled
        return textField
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.isEnabled != context.environment.isEnabled {
            nsView.isEnabled = context.environment.isEnabled
        }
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
