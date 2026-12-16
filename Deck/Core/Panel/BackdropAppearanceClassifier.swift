// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Hysteresis classifier mapping WindowServer backdrop luminance (`0.0...1.0`) to light/dark
/// Liquid Glass appearance when the user's theme preference is `.system` (Follow System).
///
/// Mirrors `BackdropAppearanceHysteresis` in `verification/Invariants.lean`:
/// - Explicit `.light` (`1`) and `.dark` (`2`) modes unconditionally override backdrop luminance.
/// - `.system` (`0`) adapts dark below `darkThreshold` (`0.38`) and light above `lightThreshold` (`0.52`),
///   preserving the current polarity inside the deadband `[0.38, 0.52]` to prevent flicker.
nonisolated enum BackdropAppearanceClassifier {
    static let darkThreshold: Double = 0.38
    static let lightThreshold: Double = 0.52
    static let initialThreshold: Double = 0.45

    enum Mode: Int, Equatable, Sendable {
        case system = 0
        case light = 1
        case dark = 2
    }

    static func resolveDark(
        mode: Mode,
        currentDark: Bool?,
        systemDark: Bool,
        luma: Double?
    ) -> Bool {
        switch mode {
        case .light:
            return false
        case .dark:
            return true
        case .system:
            guard let rawLuma = luma, rawLuma.isFinite else {
                return currentDark ?? systemDark
            }
            let clamped = min(max(rawLuma, 0.0), 1.0)
            guard let currentDark else {
                return clamped < initialThreshold
            }
            if currentDark {
                return !(clamped > lightThreshold)
            } else {
                return clamped < darkThreshold
            }
        }
    }
}
