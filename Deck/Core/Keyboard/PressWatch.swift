// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

/// Tells from repeated looks at the keyboard and the mouse whether something was pressed. A look needs no permission and shows
/// what no monitor is told: keys that a shortcut takes, such as ⌘⇥, and keys typed into a password field.
struct PressWatch {
    enum Answer { case undisturbed, disturbed, unknown }

    /// Nobody presses a key for a shorter time, so between two closer looks nothing is missed.
    static let longestGap: CGEventTimestamp = 30_000_000

    private var held: Set<Int> = []
    private var lastLook: CGEventTimestamp = 0
    private var unbrokenSince: CGEventTimestamp = 0
    private var lastPress: CGEventTimestamp = 0
    /// Until a press was seen, macOS may as well be hiding them.
    private var hasSeenPress = false

    /// - Returns: Whether something has been pressed since the look before.
    mutating func look(at time: CGEventTimestamp, held now: Set<Int>) -> Bool {
        defer {
            held = now
            lastLook = time
        }
        guard time <= lastLook + Self.longestGap else {
            unbrokenSince = time
            return false
        }
        guard !now.isSubset(of: held) else { return false }
        lastPress = time
        hasSeenPress = true
        return true
    }

    func answer(since start: CGEventTimestamp) -> Answer {
        if lastPress > start { return .disturbed }
        return hasSeenPress && unbrokenSince <= start + Self.longestGap ? .undisturbed : .unknown
    }
}
