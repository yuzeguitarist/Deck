// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Carbon
import CoreGraphics
import Foundation
import Testing

struct ModifierDoubleTapTests {
    private func flags(_ code: Int, _ flags: CGEventFlags, at milliseconds: UInt64) -> CGEvent {
        let event = CGEvent(source: nil)!
        event.type = .flagsChanged
        event.setIntegerValueField(.keyboardEventKeycode, value: Int64(code))
        event.flags = flags
        event.timestamp = milliseconds * 1_000_000
        return event
    }

    private func triggers(_ events: [CGEvent], enabled: CGEventFlags, interval: TimeInterval = 0.5) -> [UInt64] {
        var tap = ModifierDoubleTap()
        return events.filter { tap.handle($0, enabled: enabled, interval: interval) }.map { $0.timestamp / 1_000_000 }
    }

    private func optionPresses(_ times: [UInt64]) -> [CGEvent] {
        times.flatMap { time in
            [flags(kVK_Option, .maskAlternate, at: time), flags(kVK_Option, [], at: time + 20)]
        }
    }

    @Test("Delayed delivery does not change the user's double-click interval")
    func queuedEvents() {
        let events = optionPresses([100, 500, 700])
        #expect(triggers(events, enabled: .maskAlternate, interval: 0.5) == [520])
        #expect(triggers(events, enabled: .maskAlternate, interval: 0.25) == [720])
    }

    @Test("Each pair of complete taps toggles once, on release, even during a rapid sequence")
    func rapidPairs() {
        for (code, key) in [(kVK_Option, CGEventFlags.maskAlternate), (kVK_RightOption, .maskAlternate),
                            (kVK_Command, .maskCommand), (kVK_RightCommand, .maskCommand)] {
            var tap = ModifierDoubleTap()
            for index in 1...30 {
                let time = UInt64(index * 70)
                let pressed = tap.handle(flags(code, key, at: time), enabled: key, interval: 0.5)
                #expect(!pressed)
                let toggled = tap.handle(flags(code, [], at: time + 20), enabled: key, interval: 0.5)
                #expect(toggled == index.isMultiple(of: 2))
            }
        }
    }

    @Test("Releasing both sides after listener recovery cannot start a pair")
    func releasesAfterReset() {
        let releases = [flags(kVK_RightOption, .maskAlternate, at: 100), flags(kVK_Option, [], at: 120)]
        #expect(triggers(releases + optionPresses([200, 300]), enabled: .maskAlternate) == [320])
    }

    @Test("Separate complete taps of the same modifier can alternate sides")
    func alternateSides() {
        for (left, right, key) in [(kVK_Option, kVK_RightOption, CGEventFlags.maskAlternate),
                                   (kVK_Command, kVK_RightCommand, .maskCommand)] {
            let events = [flags(left, key, at: 100), flags(left, [], at: 120),
                          flags(right, key, at: 200), flags(right, [], at: 220)]
            #expect(triggers(events, enabled: key) == [220])
        }
    }

    @Test("Holding a modifier or switching modifiers starts no pair")
    func heldAndMixed() {
        let events = [
            flags(kVK_Option, .maskAlternate, at: 100),
            flags(kVK_Option, [], at: 800),
            flags(kVK_Option, .maskAlternate, at: 900),
            flags(kVK_Option, [], at: 920),
            flags(kVK_Command, .maskCommand, at: 980),
            flags(kVK_Command, [], at: 990),
            flags(kVK_Option, .maskAlternate, at: 1_000),
            flags(kVK_Option, [], at: 1_600),
        ]
        #expect(triggers(events, enabled: [.maskAlternate, .maskCommand]).isEmpty)
        let held = optionPresses([100]) + [
            flags(kVK_Option, .maskAlternate, at: 200), flags(kVK_Option, [], at: 900)
        ]
        #expect(triggers(held, enabled: .maskAlternate).isEmpty)
    }

    @Test("Using the second Option press for a shortcut does not toggle the panel")
    func secondPressIsPartOfShortcut() {
        let key = CGEvent(source: nil)!
        key.type = .keyDown
        let events = optionPresses([100]) + [
            flags(kVK_Option, .maskAlternate, at: 200), key, flags(kVK_Option, [], at: 270)
        ]
        #expect(triggers(events, enabled: .maskAlternate).isEmpty)
    }

    @Test("A press that Orbit used is no tap, and the next double tap still counts")
    func usedByOrbit() {
        for (code, key) in [(kVK_Option, CGEventFlags.maskAlternate), (kVK_RightCommand, .maskCommand)] {
            let release = flags(code, [], at: 400)
            release.setIntegerValueField(.eventSourceUserData, value: 0x4F72_6274)
            let events = [flags(code, key, at: 100), flags(code, [], at: 150), flags(code, key, at: 200), release,
                          flags(code, key, at: 500), flags(code, [], at: 550), flags(code, key, at: 600), flags(code, [], at: 650)]
            #expect(triggers(events, enabled: key) == [650])
        }
    }

    @Test("Ordinary keys and clicks cancel a pending double Command, including mouse navigation macros")
    func interrupted() {
        for type in [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown] {
            let interrupt = CGEvent(source: nil)!
            interrupt.type = type
            let between = optionPresses([100]) + [interrupt] + optionPresses([200, 300])
            #expect(triggers(between, enabled: .maskAlternate) == [320])
            let events = [
                flags(kVK_RightCommand, .maskCommand, at: 100),
                interrupt,
                flags(kVK_RightCommand, [], at: 140),
                flags(kVK_Command, .maskCommand, at: 220),
                flags(kVK_Command, [], at: 250),
                flags(kVK_Command, .maskCommand, at: 340),
                flags(kVK_Command, [], at: 370),
            ]
            #expect(triggers(events, enabled: .maskCommand) == [370])
        }
    }

    @Test("Shortcuts that software sends, one right after the other, are no double tap")
    func software() {
        let events = [100, 200].flatMap { time in
            [flags(kVK_Command, .maskCommand, at: time), flags(kVK_Command, [], at: time + 5)]
        }
        #expect(triggers(events, enabled: .maskCommand).isEmpty)
    }

    @Test("Both sides held together, other modifiers and disabled shortcuts cannot trigger a pair")
    func chords() {
        let events = [
            flags(kVK_Option, .maskAlternate, at: 100),
            flags(kVK_RightOption, .maskAlternate, at: 150),
            flags(kVK_Option, .maskAlternate, at: 180),
            flags(kVK_RightOption, [], at: 200),
            flags(kVK_RightOption, .maskAlternate, at: 240),
            flags(kVK_Shift, [.maskAlternate, .maskShift], at: 260),
            flags(kVK_Shift, .maskAlternate, at: 275),
            flags(kVK_RightOption, [], at: 290),
            flags(kVK_Option, .maskAlternate, at: 340),
            flags(kVK_Option, [], at: 360),
            flags(kVK_Command, .maskCommand, at: 390),
            flags(kVK_Command, [], at: 430),
            flags(kVK_Command, .maskCommand, at: 490),
            flags(kVK_Command, [], at: 510),
        ]
        #expect(triggers(events, enabled: .maskAlternate).isEmpty)
    }
}
