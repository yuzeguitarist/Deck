// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Colours of the chat window: neutral, never the system accent.
enum AIChatColors {
    // Stronger than the system's label colours.
    nonisolated static let ink = color(light: 0.88, dark: 0.94)
    nonisolated static let secondaryInk = color(light: 0.6, dark: 0.68)
    static let text = Color(nsColor: ink)
    static let secondary = Color(nsColor: secondaryInk)
    static let tertiary = Color(nsColor: color(light: 0.43, dark: 0.48))

    /// What the window is made of. On glass a trace of what lies behind it is left.
    static func sheet(isDark: Bool, isOpaque: Bool) -> NSColor {
        NSColor(white: isDark ? 0.11 : 0.96, alpha: isOpaque ? 1 : 0.88)
    }

    /// The light along the edge of the window.
    static func rim(isDark: Bool) -> NSColor {
        NSColor(white: 1, alpha: isDark ? 0.1 : 0.6)
    }

    /// Under the message field and the history: a step lighter than the window.
    static let plate = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor(white: 1, alpha: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0.06 : 0.6)
    })
    static let bubble = Color(lightOpacity: 0.07, darkOpacity: 0.11)
    static let block = Color(lightOpacity: 0.04, darkOpacity: 0.055)
    /// Of what lies on the conversation or on a plate, and once more a step lighter.
    static let floating = Color(light: "FFFFFF", dark: "3A3A3C")
    static let hairline = Color(lightOpacity: 0.1, darkOpacity: 0.12)
    static let hover = SettingsColors.controlHover
    static let pressed = SettingsColors.controlPressed

    static let primaryFill = SettingsColors.accentButton
    static let primaryText = Color(light: "FFFFFF", dark: "1C1C1E")
    static let danger = SettingsColors.danger

    nonisolated static let selection = color(light: 0.14, dark: 0.24)
    nonisolated static let inlineCode = color(light: 0.06, dark: 0.12)
    nonisolated static let line = color(light: 0.13, dark: 0.18)
    nonisolated static let underline = color(light: 0.32, dark: 0.42)
    nonisolated static let placeholder = color(light: 0.4, dark: 0.45)
    nonisolated static let quote = color(light: 0.62, dark: 0.68)
    nonisolated static let scrollBar = color(light: 0.28, dark: 0.36)

    private nonisolated static let appearanceNames: [NSAppearance.Name] = [
        .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua
    ]

    /// Black on a light window, white on a dark one, and more of it for those who need more contrast.
    private nonisolated static func color(light: CGFloat, dark: CGFloat) -> NSColor {
        let lightNormal = NSColor(white: 0, alpha: min(1, light))
        let lightHighContrast = NSColor(white: 0, alpha: min(1, light * 1.35))
        let darkNormal = NSColor(white: 1, alpha: min(1, dark))
        let darkHighContrast = NSColor(white: 1, alpha: min(1, dark * 1.35))
        return NSColor(name: nil) { appearance in
            switch appearance.bestMatch(from: Self.appearanceNames) {
            case .darkAqua: return darkNormal
            case .accessibilityHighContrastDarkAqua: return darkHighContrast
            case .accessibilityHighContrastAqua: return lightHighContrast
            default: return lightNormal
            }
        }
    }
}
