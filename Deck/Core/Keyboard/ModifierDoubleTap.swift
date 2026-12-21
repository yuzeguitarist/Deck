// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Carbon
import CoreGraphics
import Foundation

struct ModifierDoubleTap {
    static let eventMask = [CGEventType.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        .reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }

    private struct Press {
        let key: CGEventFlags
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
        let key: CGEventFlags
        switch Int(event.getIntegerValueField(.keyboardEventKeycode)) {
        case kVK_Option, kVK_RightOption: key = .maskAlternate
        case kVK_Command, kVK_RightCommand: key = .maskCommand
        default: return cancel()
        }

        if flags.contains(key) {
            guard enabled.contains(key), !previous.contains(key),
                  flags.intersection([.maskAlternate, .maskCommand, .maskControl, .maskShift]) == key else {
                return cancel()
            }
            held = Press(key: key, time: event.timestamp)
            return false
        }

        guard let held, held.key == key, held.isWithin(interval, of: event.timestamp) else { return cancel() }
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
