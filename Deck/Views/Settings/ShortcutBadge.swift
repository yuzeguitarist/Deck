// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

struct ShortcutBadge: View {
    let keys: String
    let description: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 6) {
            Text(keys)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(SettingsColors.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(SettingsColors.surface)
                        .shadow(color: colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.1), radius: 0.5, y: 1)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(colorScheme == .dark ? Color.white.opacity(0.1) : Color.black.opacity(0.12), lineWidth: 0.5)
                        )
                )
            Text(description)
                .font(.system(size: 10))
                .foregroundStyle(SettingsColors.textTertiary)
        }
    }
}
