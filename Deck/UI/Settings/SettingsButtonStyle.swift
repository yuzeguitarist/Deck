// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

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
    /// When true, marks the pasteboard item as concealed/transient so clipboard managers do not record secrets (N19).
    var isSensitive = false
    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        SettingsIconButton(systemName: copied ? "checkmark" : "doc.on.doc", help: help) {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setString(value, forType: .string)
            if isSensitive {
                item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
                item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
            }
            pasteboard.writeObjects([item])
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
