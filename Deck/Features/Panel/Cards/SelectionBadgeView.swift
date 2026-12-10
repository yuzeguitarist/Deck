// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The place of an item in a selection of several, which is the order in which they are pasted.
struct SelectionBadgeView: View {
    let number: Int
    /// The color around it, so that it stands apart from what lies under it.
    var ring: Color = Const.cardContentBackground

    var body: some View {
        Text(verbatim: "\(number)")
            .font(.system(size: 11, weight: .semibold))
            .monospacedDigit()
            .contentTransition(.numericText(value: Double(number)))
            .foregroundStyle(Color(light: "FFFFFF", dark: "1C1C1E"))
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 20)
            .background(SettingsColors.accentButton, in: Capsule())
            .padding(1.5)
            .background(ring, in: Capsule())
            .accessibilityHidden(true)
    }
}

extension View {
    /// Shows the badge with a short spring, and keeps the rest of the card where it is.
    func selectionBadge(_ number: Int?, alignment: Alignment, padding: EdgeInsets) -> some View {
        overlay(alignment: alignment) {
            if let number {
                SelectionBadgeView(number: number)
                    .padding(padding)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.6).combined(with: .opacity),
                        removal: .opacity.animation(.easeOut(duration: 0.1))
                    ))
            }
        }
        .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .snappy(duration: 0.18, extraBounce: 0), value: number)
    }
}
