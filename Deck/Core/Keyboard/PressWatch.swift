// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

/// Tells from repeated looks at the keyboard whether a key was pressed. A look needs no permission and shows what no monitor is
/// told: keys that a shortcut takes, such as ⌘⇥. Only the number of keys that are down gets here, never which ones.
struct PressWatch {
    enum Answer { case undisturbed, disturbed, unknown }

    /// Nobody presses a key for a shorter time, so between two closer looks nothing is missed.
    static let longestGap: CGEventTimestamp = 30_000_000
    /// Nobody lets go of a modifier key sooner, but software that sends shortcuts does, with keys too short for a look.
    static let shortestPress: CGEventTimestamp = 20_000_000

    private var keysDown = 0
    private var lastLook: CGEventTimestamp = 0
    private var unbrokenSince: CGEventTimestamp = 0
    /// The first look found a key down that may be older or newer than the modifier key which led to that look.
    private var beganWithKey = false
    private var lastPress: CGEventTimestamp = 0
    /// Until a press was seen, macOS may as well be hiding them.
    private var hasSeenPress = false

    /// - Returns: Whether something has been pressed since the look before.
    mutating func look(at time: CGEventTimestamp, keysDown now: Int) -> Bool {
        defer {
            keysDown = now
            lastLook = time
        }
        guard time <= lastLook + Self.longestGap else {
            unbrokenSince = time
            beganWithKey = now > 0
            return false
        }
        guard now > keysDown else { return false }
        lastPress = time
        hasSeenPress = true
        return true
    }

    /// - Parameter modifiers: When the modifier key of a double tap went down, up, down and up.
    func answer(during modifiers: [CGEventTimestamp]) -> Answer {
        guard modifiers.count == 4, lastLook >= modifiers[3] else { return .unknown }
        let start = modifiers[0]
        if lastPress > start { return .disturbed }
        let isByHand = modifiers[1] >= start + Self.shortestPress && modifiers[3] >= modifiers[2] + Self.shortestPress
        let sawItAll = unbrokenSince <= start || unbrokenSince <= start + Self.longestGap && !beganWithKey
        return hasSeenPress && isByHand && sawItAll ? .undisturbed : .unknown
    }
}
