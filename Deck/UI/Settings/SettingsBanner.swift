// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// A notice inside a card, or on its own between sections.
struct SettingsBanner<Actions: View>: View {
    enum Kind {
        case warning
        case info
    }

    let kind: Kind
    var title: String?
    let message: String
    let actions: Actions

    init(_ kind: Kind, title: String? = nil, message: String, @ViewBuilder actions: () -> Actions) {
        self.kind = kind
        self.title = title
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: kind == .warning ? "exclamationmark.triangle" : "info.circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(kind == .warning ? SettingsColors.warning : SettingsColors.textSecondary)
                .frame(width: 16)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 6) {
                if let title {
                    Text(title)
                        .font(.system(size: SettingsMetrics.titleFontSize, weight: .medium))
                        .foregroundStyle(SettingsColors.textPrimary)
                }
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                actions
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(kind == .warning ? SettingsColors.warningFill : SettingsColors.surfaceVariant)
        }
        .overlay {
            if kind == .warning {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(SettingsColors.warningStroke, lineWidth: 1)
            }
        }
    }
}

extension SettingsBanner where Actions == EmptyView {
    init(_ kind: Kind, title: String? = nil, message: String) {
        self.init(kind, title: title, message: message) { EmptyView() }
    }
}

/// A dot and a word for the state of a service.
struct SettingsStatusLabel: View {
    enum State {
        case on
        case off
        case working
        case warning
    }

    let state: State
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            if state == .working {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
            }
            Text(text)
                .font(.system(size: SettingsMetrics.titleFontSize))
                .foregroundStyle(SettingsColors.textSecondary)
                .lineLimit(1)
        }
    }

    private var color: Color {
        switch state {
        case .on: return SettingsColors.success
        case .off: return Color(nsColor: .tertiaryLabelColor)
        case .working: return SettingsColors.textTertiary
        case .warning: return SettingsColors.warning
        }
    }
}
