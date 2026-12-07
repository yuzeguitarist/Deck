// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import SwiftUI

extension Const {
    static let primaryBackground: Color = Color(nsColor: .windowBackgroundColor)
    static let secondaryBackground: Color = Color(nsColor: .controlBackgroundColor)
    static let cardBackground: Color = Color.white.opacity(0.1)
    static let selectionColor: Color = Color.white.opacity(0.2)
    static let borderColor: Color = Color.white.opacity(0.1)

    /// Builds an AppKit dynamic color from a nonisolated context.
    ///
    /// With the Deck target's default `MainActor` isolation, creating the dynamic
    /// provider closure from a SwiftUI view/static member can make the closure
    /// MainActor-isolated. SwiftUI may resolve colors from its async DisplayLink
    /// renderer, so keep the provider itself nonisolated to avoid executor traps.
    nonisolated static func adaptiveColor(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return dark
            } else {
                return light
            }
        })
    }

    /// Darker gray in light mode; unchanged in dark mode
    nonisolated static func adaptiveGray(_ lightOpacity: Double = 0.5, darkOpacity: Double = 0.3) -> Color {
        adaptiveColor(
            light: NSColor.black.withAlphaComponent(lightOpacity),
            dark: NSColor.white.withAlphaComponent(darkOpacity)
        )
    }

    /// Card selection border color; dark border in light mode
    static let selectionBorderColor: Color = adaptiveColor(
        light: NSColor.black.withAlphaComponent(0.4),
        dark: NSColor.white.withAlphaComponent(0.5)
    )

    /// Color of the quick-paste `#` index in the vertical row subtitle (same layout as queue mode, which stays `.orange`).
    static let verticalQuickPasteSubtitleIndexColor: Color = adaptiveColor(
        light: NSColor.black.withAlphaComponent(0.52),
        dark: NSColor.white.withAlphaComponent(0.72)
    )

    /// Card header background; higher contrast
    static let cardHeaderBackground: Color = {
        if #available(macOS 26.0, *) {
            // Close to the white card body so the header doesn't melt into the glass panel.
            return adaptiveColor(
                light: NSColor(red: 0.955, green: 0.955, blue: 0.97, alpha: 1.0),
                dark: NSColor(red: 0.27, green: 0.27, blue: 0.285, alpha: 1.0)
            )
        }
        return adaptiveColor(
            light: NSColor(red: 0.92, green: 0.92, blue: 0.94, alpha: 0.98),
            dark: NSColor(red: 0.22, green: 0.22, blue: 0.24, alpha: 0.95)
        )
    }()

    /// Card content background; Material Design style surface color
    static let cardContentBackground: Color = {
        if #available(macOS 26.0, *) {
            return adaptiveColor(
                light: NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
                dark: NSColor(red: 0.215, green: 0.215, blue: 0.23, alpha: 1.0)
            )
        }
        return adaptiveColor(
            light: NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.98),
            dark: NSColor(red: 0.17, green: 0.17, blue: 0.18, alpha: 0.98)
        )
    }()

    /// Button/element background; higher contrast
    static let elementBackground: Color = adaptiveColor(
        light: NSColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.06),
        dark: NSColor(red: 0.28, green: 0.28, blue: 0.30, alpha: 0.9)
    )

    /// Popup frosted-glass overlay; raised background opacity
    static let panelOverlay: Color = {
        if #available(macOS 26.0, *) {
            return adaptiveColor(
                light: NSColor.white.withAlphaComponent(0.06),
                dark: NSColor.black.withAlphaComponent(0.10)
            )
        }
        return adaptiveColor(
            light: NSColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 0.5),
            dark: NSColor(red: 0.12, green: 0.12, blue: 0.14, alpha: 0.55)
        )
    }()

    /// Card shadow; stronger in light mode
    static let cardShadowColor: Color = adaptiveColor(
        light: NSColor.black.withAlphaComponent(0.15),
        dark: NSColor.black.withAlphaComponent(0.3)
    )

    static let cardShadowRadius: CGFloat = {
        if NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return 6.0
        } else {
            return 10.0
        }
    }()
}
