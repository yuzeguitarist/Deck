// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Semantic colors of the settings window, built on dynamic system colors and neutral overlays
/// so they hold up on glass, in light and dark mode and with increased contrast.
struct SettingsColors {
    static var background: Color {
        Color(nsColor: .windowBackgroundColor)
    }

    /// Fill of a section card
    static var surface: Color {
        Color(lightOpacity: 0.035, darkOpacity: 0.05)
    }

    /// Fill of fields, keycaps and filled controls inside a card
    static var surfaceVariant: Color {
        Color(lightOpacity: 0.06, darkOpacity: 0.08)
    }

    static var textPrimary: Color {
        Color(nsColor: NSColor.labelColor.solid)
    }

    static var textSecondary: Color {
        Color(nsColor: NSColor.secondaryLabelColor.solid)
    }

    static var textTertiary: Color {
        Color(nsColor: NSColor.tertiaryLabelColor.solid)
    }

    static var divider: Color {
        Color(lightOpacity: 0.08, darkOpacity: 0.09)
    }

    /// Neutral accent: the settings window never uses the system blue (switches keep the system accent).
    static var accent: Color {
        Color(nsColor: .labelColor)
    }

    /// Fill of a primary button
    static var accentButton: Color {
        Color(light: "1C1C1E", dark: "F2F2F7")
    }

    static var sidebarSelected: Color {
        Color(lightOpacity: 0.085, darkOpacity: 0.11)
    }

    static var sidebarHover: Color {
        Color(lightOpacity: 0.045, darkOpacity: 0.06)
    }

    static var controlHover: Color {
        Color(lightOpacity: 0.06, darkOpacity: 0.08)
    }

    static var controlPressed: Color {
        Color(lightOpacity: 0.1, darkOpacity: 0.13)
    }

    static var menuHighlight: Color {
        Color(lightOpacity: 0.08, darkOpacity: 0.12)
    }

    /// Laid on the glass of a menu, so its text can be read over any other
    static var menuSheet: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.16, alpha: 0.88) : NSColor(white: 1, alpha: 0.88)
        })
    }

    static var menuHairline: Color {
        Color(lightOpacity: 0.12, darkOpacity: 0.16)
    }

    /// Brief highlight of the row a search jumped to
    static var searchFlash: Color {
        Color(lightOpacity: 0.09, darkOpacity: 0.12)
    }

    static var warning: Color {
        Color(nsColor: .systemOrange)
    }

    static var warningFill: Color {
        Color(nsColor: .systemOrange).opacity(0.08)
    }

    static var warningStroke: Color {
        Color(nsColor: .systemOrange).opacity(0.35)
    }

    static var success: Color {
        Color(nsColor: .systemGreen)
    }

    static var danger: Color {
        Color(nsColor: .systemRed)
    }
}

extension Color {
    init(light: String, dark: String) {
        self.init(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(Color(hex: dark))
            } else {
                return NSColor(Color(hex: light))
            }
        }))
    }

    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3:
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6:
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }

    /// Neutral overlay: black in light mode, white in dark mode.
    init(lightOpacity: CGFloat, darkOpacity: CGFloat) {
        self.init(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor.white.withAlphaComponent(darkOpacity)
            } else {
                return NSColor.black.withAlphaComponent(lightOpacity)
            }
        }))
    }
}
