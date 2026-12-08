// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// A part of a whole as a thin bar, black or white on grey: a share, or how far something is.
struct SettingsFractionBar: View {
    let fraction: Double
    let width: CGFloat
    private let height: CGFloat = 5

    var body: some View {
        Capsule()
            .fill(SettingsColors.surfaceVariant)
            .frame(width: width, height: height)
            .overlay(alignment: .leading) {
                if fraction > 0 {
                    Capsule()
                        .fill(SettingsColors.accentButton)
                        .frame(width: max(height, width * min(fraction, 1)))
                }
            }
            .accessibilityHidden(true)
    }
}
