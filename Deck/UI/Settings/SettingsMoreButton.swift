// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The "···" button at the end of a row; its menu hangs from its right edge.
struct SettingsMoreButton: View {
    var help = NSLocalizedString("更多", comment: "Settings: more actions button")
    let entries: () -> [SettingsMenuEntry]

    var body: some View {
        SettingsMenuTrigger(alignment: .trailing, entries: entries) { isOpen in
            SettingsMoreFace(isOpen: isOpen)
        }
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct SettingsMoreFace: View {
    let isOpen: Bool
    @State private var isHovered = false

    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(SettingsColors.textSecondary)
            .frame(width: 28, height: 24)
            .background {
                RoundedRectangle(cornerRadius: SettingsQuietButtonStyle.cornerRadius, style: .continuous)
                    .fill(isOpen ? SettingsColors.controlPressed : (isHovered ? SettingsColors.controlHover : .clear))
            }
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}
