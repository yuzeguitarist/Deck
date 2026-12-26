// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Testing

struct PressWatchTests {
    /// Looks every 10 ms at a key that is held during `presses`, all in milliseconds.
    private func watch(from start: Int = 1_000, to end: Int, presses: [Range<Int>], skipping gap: Range<Int> = 0..<0) -> PressWatch {
        var watch = PressWatch()
        // One press long before: macOS shows them.
        for time in stride(from: 0, through: 100, by: 10) {
            _ = watch.look(at: ms(time), keysDown: (40..<70).contains(time) ? 1 : 0)
        }
        for time in stride(from: start, through: end, by: 10) where !gap.contains(time) {
            _ = watch.look(at: ms(time), keysDown: presses.count { $0.contains(time) })
        }
        return watch
    }

    private func ms(_ time: Int) -> CGEventTimestamp { CGEventTimestamp(time) * 1_000_000 + 1_000_000_000 }

    /// Down, up, down and up of the modifier key.
    private func tap(at start: Int, hold: Int = 50) -> [CGEventTimestamp] { [ms(start), ms(start + hold), ms(start + 120), ms(start + 120 + hold)] }

    @Test("A double tap counts right after typing")
    func afterTyping() {
        #expect(watch(to: 1_200, presses: []).answer(during: tap(at: 1_000)) == .undisturbed)
        #expect(watch(to: 1_200, presses: [900..<990]).answer(during: tap(at: 1_000)) == .undisturbed)
    }

    @Test("A key during the double tap is noticed at whatever moment, also the same key twice")
    func duringTheDoubleTap() {
        for press in stride(from: 1_010, to: 1_180, by: 1) {
            #expect(watch(to: 1_200, presses: [press..<(press + 20)]).answer(during: tap(at: 1_000)) == .disturbed)
        }
        #expect(watch(from: 900, to: 1_200, presses: [940..<1_030, 1_060..<1_090]).answer(during: tap(at: 1_000)) == .disturbed)
    }

    @Test("A key before the first press does not count against a later double tap")
    func afterAChord() {
        #expect(watch(to: 1_600, presses: [1_050..<1_100]).answer(during: tap(at: 1_300)) == .undisturbed)
    }

    @Test("What may have been missed is not called undisturbed")
    func gaps() {
        #expect(watch(to: 1_200, presses: [], skipping: 1_050..<1_100).answer(during: tap(at: 1_000)) == .unknown)
        // A key of 20 ms fits between two looks that are 30 ms apart.
        #expect(watch(to: 1_200, presses: [1_051..<1_071], skipping: 1_051..<1_079).answer(during: tap(at: 1_000)) == .unknown)
        #expect(watch(from: 1_060, to: 1_200, presses: []).answer(during: tap(at: 1_000)) == .unknown)
        // Pressed before or after the modifier key, but in any case before the first look.
        #expect(watch(from: 1_020, to: 1_200, presses: [1_010..<1_090]).answer(during: tap(at: 1_000)) == .unknown)
    }

    @Test("Looks that ended before the double tap say nothing about it, as when a password field came in between")
    func stoppedLooking() {
        #expect(watch(to: 1_100, presses: []).answer(during: tap(at: 1_000)) == .unknown)
        #expect(watch(to: 1_200, presses: []).answer(during: tap(at: 5_000)) == .unknown)
    }

    @Test("A key pressed while another is still down is noticed, and one that takes its place is not ruled out")
    func rollover() {
        #expect(watch(from: 900, to: 1_200, presses: [940..<1_100, 1_060..<1_140]).answer(during: tap(at: 1_000)) == .disturbed)
        #expect(watch(from: 900, to: 1_200, presses: [940..<1_135, 1_136..<1_180]).answer(during: tap(at: 1_000)) == .unknown)
        #expect(watch(from: 900, to: 1_200, presses: [940..<1_060]).answer(during: tap(at: 1_000)) == .unknown)
    }

    @Test("Shortcuts that software sends may be too short to be seen")
    func software() {
        #expect(watch(to: 1_200, presses: []).answer(during: tap(at: 1_000, hold: 5)) == .unknown)
    }

    @Test("Where macOS never shows a key, there is no answer")
    func hiddenKeys() {
        var watch = PressWatch()
        for time in stride(from: 1_000, through: 1_200, by: 10) {
            let isPress = watch.look(at: ms(time), keysDown: 0)
            #expect(!isPress)
        }
        #expect(watch.answer(during: tap(at: 1_000)) == .unknown)
    }
}
