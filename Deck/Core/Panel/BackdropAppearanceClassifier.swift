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

    /// Whether a background asks for one of the two looks, and not just for the one that is shown.
    static func isClear(_ luma: Double) -> Bool {
        luma < darkThreshold || luma > lightThreshold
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

/// What the panel has seen behind it in one place, to choose its first look before the system tells how
/// light the background is. That takes up to a quarter of a second, and a wrong first look flashes.
nonisolated struct BackdropEvidence: Equatable, Sendable {
    /// How often it was dark, less how often it was light, lately.
    private(set) var balance: Int

    static let limit = 3
    /// One dark page in a browser must not turn the panel dark over the next light one.
    static let needed = 2

    init(balance: Int = 0) {
        self.balance = min(max(balance, -Self.limit), Self.limit)
    }

    mutating func note(isDark: Bool) {
        // A surprise weighs more than a confirmation, so a place that has changed is trusted no longer.
        let isSurprise = isDark ? balance < 0 : balance > 0
        self = BackdropEvidence(balance: isSurprise ? 0 : balance + (isDark ? 1 : -1))
    }

    /// Nil where the look of the system is the better guess.
    var isDark: Bool? {
        abs(balance) >= Self.needed ? balance > 0 : nil
    }
}
