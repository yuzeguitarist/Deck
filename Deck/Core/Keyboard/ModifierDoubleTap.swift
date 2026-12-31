// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Carbon
import CoreGraphics
import Foundation

struct ModifierDoubleTap {
    /// Nobody lets go of a key sooner. Software that sends shortcuts does.
    private static let shortestPress: CGEventTimestamp = 20 * NSEC_PER_MSEC

    /// "Orbt". Orbit puts it on the changes of modifier keys that it used to open its ring.
    private static let orbitMark: Int64 = 0x4F72_6274

    private struct Press {
        let key: CGEventFlags
        let code: Int
        let time: CGEventTimestamp

        func isWithin(_ interval: TimeInterval, of timestamp: CGEventTimestamp) -> Bool {
            timestamp >= time && TimeInterval(timestamp - time) / TimeInterval(NSEC_PER_SEC) <= interval
        }
    }

    private var previousFlags: CGEventFlags = []
    private var held: Press?
    private var firstTap: Press?

    mutating func handle(_ event: CGEvent, enabled: CGEventFlags, interval: TimeInterval) -> Bool {
        guard event.type == .flagsChanged else { return cancel() }

        let flags = event.flags
        let previous = previousFlags
        previousFlags = flags
        guard event.getIntegerValueField(.eventSourceUserData) != Self.orbitMark else { return cancel() }
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let key: CGEventFlags
        switch code {
        case kVK_Option, kVK_RightOption: key = .maskAlternate
        case kVK_Command, kVK_RightCommand: key = .maskCommand
        default: return cancel()
        }

        if flags.contains(key) {
            guard enabled.contains(key), !previous.contains(key),
                  flags.intersection([.maskAlternate, .maskCommand, .maskControl, .maskShift]) == key else {
                return cancel()
            }
            held = Press(key: key, code: code, time: event.timestamp)
            return false
        }

        guard let held, held.code == code, held.isWithin(interval, of: event.timestamp),
              event.timestamp - held.time >= Self.shortestPress else { return cancel() }
        self.held = nil
        if let firstTap, firstTap.key == key, firstTap.isWithin(interval, of: held.time) {
            self.firstTap = nil
            return true
        }
        firstTap = held
        return false
    }

    private mutating func cancel() -> Bool {
        held = nil
        firstTap = nil
        return false
    }
}
