// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// WCAG AA verified 4-appearance color tokens for Paste Stack & Queue Mode surfaces.
///
/// Kept `nonisolated` so AppKit dynamic color provider closures never inherit `@MainActor`
/// isolation when SwiftUI resolves colors on its async DisplayLink renderer.
nonisolated enum PasteStackColors {
    static func dynamic(
        light: NSColor,
        dark: NSColor,
        lightHighContrast: NSColor? = nil,
        darkHighContrast: NSColor? = nil
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: [
                .accessibilityHighContrastDarkAqua,
                .accessibilityHighContrastAqua,
                .darkAqua,
                .aqua
            ]) {
            case .accessibilityHighContrastDarkAqua: return darkHighContrast ?? dark
            case .accessibilityHighContrastAqua:     return lightHighContrast ?? light
            case .darkAqua:                          return dark
            default:                                 return light
            }
        })
    }

    /// WCAG AA verified warm orange ink for text, index "1", "⌘V" keycap, active "Aa", stack icon.
    static let accentInk = dynamic(
        light:             NSColor(srgbRed: 0.651, green: 0.267, blue: 0.000, alpha: 1.0), // #A64400
        dark:              NSColor(srgbRed: 1.000, green: 0.663, blue: 0.251, alpha: 1.0), // #FFA940
        lightHighContrast: NSColor(srgbRed: 0.549, green: 0.220, blue: 0.000, alpha: 1.0), // #8C3800
        darkHighContrast:  NSColor(srgbRed: 1.000, green: 0.729, blue: 0.361, alpha: 1.0)  // #FFBA5C
    )

    /// Graphical orange fill for Ready status dot (WCAG non-text >= 3:1).
    static let accentDot = dynamic(
        light:             NSColor(srgbRed: 0.851, green: 0.384, blue: 0.000, alpha: 1.0), // #D96200
        dark:              NSColor(srgbRed: 1.000, green: 0.624, blue: 0.039, alpha: 1.0), // #FF9F0A
        lightHighContrast: NSColor(srgbRed: 0.651, green: 0.267, blue: 0.000, alpha: 1.0), // #A64400
        darkHighContrast:  NSColor(srgbRed: 1.000, green: 0.729, blue: 0.361, alpha: 1.0)  // #FFBA5C
    )

    /// Row #1 Next-to-Paste & active "Aa" warm orange wash.
    static let rowActiveFill = dynamic(
        light:             NSColor(srgbRed: 0.960, green: 0.490, blue: 0.000, alpha: 0.13),
        dark:              NSColor(srgbRed: 1.000, green: 0.620, blue: 0.100, alpha: 0.16),
        lightHighContrast: NSColor(srgbRed: 0.960, green: 0.490, blue: 0.000, alpha: 0.18),
        darkHighContrast:  NSColor(srgbRed: 1.000, green: 0.620, blue: 0.100, alpha: 0.22)
    )

    /// Slightly deepened warm orange wash when hovering Row #1 (avoids mixing cool gray over warm tint).
    static let rowActiveHoverFill = dynamic(
        light:             NSColor(srgbRed: 0.960, green: 0.490, blue: 0.000, alpha: 0.17),
        dark:              NSColor(srgbRed: 1.000, green: 0.620, blue: 0.100, alpha: 0.20),
        lightHighContrast: NSColor(srgbRed: 0.960, green: 0.490, blue: 0.000, alpha: 0.22),
        darkHighContrast:  NSColor(srgbRed: 1.000, green: 0.620, blue: 0.100, alpha: 0.26)
    )

    /// Row #1 & active "Aa" inner hairline border (0.5pt standard, 1.0pt High Contrast).
    static let rowActiveStroke = dynamic(
        light:             NSColor(srgbRed: 0.784, green: 0.353, blue: 0.000, alpha: 0.22),
        dark:              NSColor(srgbRed: 1.000, green: 0.663, blue: 0.251, alpha: 0.24),
        lightHighContrast: NSColor(srgbRed: 0.549, green: 0.220, blue: 0.000, alpha: 0.55),
        darkHighContrast:  NSColor(srgbRed: 1.000, green: 0.729, blue: 0.361, alpha: 0.60)
    )

    /// Row #1 trailing shortcut keycap background.
    static let keycapFill = dynamic(
        light:             NSColor(srgbRed: 0.784, green: 0.353, blue: 0.000, alpha: 0.12),
        dark:              NSColor(srgbRed: 1.000, green: 0.624, blue: 0.039, alpha: 0.20),
        lightHighContrast: NSColor(srgbRed: 0.651, green: 0.267, blue: 0.000, alpha: 0.18),
        darkHighContrast:  NSColor(srgbRed: 1.000, green: 0.729, blue: 0.361, alpha: 0.28)
    )

    /// Rows #2–N preview text (higher contrast than secondaryLabelColor over translucent glass).
    static let rowSecondaryText = dynamic(
        light:             NSColor.black.withAlphaComponent(0.76),
        dark:              NSColor.white.withAlphaComponent(0.78),
        lightHighContrast: NSColor.black.withAlphaComponent(0.92),
        darkHighContrast:  NSColor.white.withAlphaComponent(0.94)
    )

    /// Header count, Ready hint, inactive pills.
    static let textSecondary = dynamic(
        light:             NSColor.black.withAlphaComponent(0.62),
        dark:              NSColor.white.withAlphaComponent(0.66),
        lightHighContrast: NSColor.black.withAlphaComponent(0.84),
        darkHighContrast:  NSColor.white.withAlphaComponent(0.86)
    )

    /// Footer hints, muted indices 2–50, ephemeral eye.slash icon.
    static let textMuted = dynamic(
        light:             NSColor.black.withAlphaComponent(0.56),
        dark:              NSColor.white.withAlphaComponent(0.60),
        lightHighContrast: NSColor.black.withAlphaComponent(0.80),
        darkHighContrast:  NSColor.white.withAlphaComponent(0.82)
    )

    /// Completion checkmark accent (State E).
    static let doneAccent = dynamic(
        light:             NSColor(srgbRed: 0.106, green: 0.498, blue: 0.216, alpha: 1.0), // #1B7F37
        dark:              NSColor(srgbRed: 0.188, green: 0.820, blue: 0.345, alpha: 1.0), // #30D158
        lightHighContrast: NSColor(srgbRed: 0.075, green: 0.400, blue: 0.165, alpha: 1.0),
        darkHighContrast:  NSColor(srgbRed: 0.300, green: 0.900, blue: 0.450, alpha: 1.0)
    )

    /// Crisp 1.0pt outer border applied when macOS Increase Contrast is active.
    static let outerHighContrastStroke = dynamic(
        light:             NSColor.black.withAlphaComponent(0.32),
        dark:              NSColor.white.withAlphaComponent(0.36),
        lightHighContrast: NSColor.black.withAlphaComponent(0.45),
        darkHighContrast:  NSColor.white.withAlphaComponent(0.50)
    )

    /// Elevated surface fill for a row being actively dragged to reorder.
    static let dragLiftedFill = dynamic(
        light:             NSColor(white: 1.0, alpha: 0.92),
        dark:              NSColor(white: 0.24, alpha: 0.94),
        lightHighContrast: NSColor(white: 1.0, alpha: 0.98),
        darkHighContrast:  NSColor(white: 0.28, alpha: 0.98)
    )
}
