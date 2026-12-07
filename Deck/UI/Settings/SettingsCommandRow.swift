// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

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
