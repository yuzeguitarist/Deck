// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

struct QuickPasteBadgeView: View {
    let number: Int
    @Environment(\.colorScheme) private var colorScheme

    private var foregroundColor: Color {
        if colorScheme == .dark {
            return Color.white.opacity(0.72)
        }
        return Color.black.opacity(0.42)
    }

    private var backgroundColor: Color {
        if colorScheme == .dark {
            return Color.black.opacity(0.88)
        }
        return Color.white.opacity(0.96)
    }

    var body: some View {
        HStack(spacing: 1.5) {
            Image(systemName: "list.number")
                .font(.system(size: 11, weight: .regular))

            Text("\(number)")
                .font(.system(size: 12, weight: .regular))
        }
        .foregroundStyle(foregroundColor)
        .padding(.horizontal, 3)
        .padding(.vertical, 1.5)
        .background(
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(backgroundColor)
        )
        .fixedSize()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
