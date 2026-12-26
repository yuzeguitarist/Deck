// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

/// Tells from the events of a monitor whether an event tap hears the modifier keys. macOS can withhold events from a tap that
/// it calls enabled. The tap may still be about to deliver the event at hand, so each event answers for the one before.
struct ModifierTapWatch {
    private var lastFromTap: CGEventTimestamp = 0
    private var lastFromMonitor: CGEventTimestamp = 0
    private(set) var isTapSilent = false

    mutating func heardFromTap(at time: CGEventTimestamp) {
        lastFromTap = time
        if time >= lastFromMonitor { isTapSilent = false }
    }

    mutating func heardFromMonitor(at time: CGEventTimestamp) {
        isTapSilent = lastFromTap < lastFromMonitor
        lastFromMonitor = time
    }
}
