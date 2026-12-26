// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Testing

struct PressWatchTests {
    private static let key = 9

    /// Looks every 10 ms at a key that is held during `presses`, all in milliseconds.
    private func watch(from start: Int = 1_000, to end: Int, presses: [Range<Int>], skipping gap: Range<Int> = 0..<0) -> PressWatch {
        var watch = PressWatch()
        // One press long before: macOS shows them.
        for time in stride(from: 0, through: 100, by: 10) {
            _ = watch.look(at: ms(time), held: (40..<70).contains(time) ? [Self.key] : [])
        }
        for time in stride(from: start, through: end, by: 10) where !gap.contains(time) {
            _ = watch.look(at: ms(time), held: presses.contains { $0.contains(time) } ? [Self.key] : [])
        }
        return watch
    }

    private func ms(_ time: Int) -> CGEventTimestamp { CGEventTimestamp(time) * 1_000_000 + 1_000_000_000 }

    @Test("A double tap counts right after typing, also while the last key is still down")
    func afterTyping() {
        #expect(watch(to: 1_200, presses: []).answer(since: ms(1_000)) == .undisturbed)
        #expect(watch(to: 1_200, presses: [900..<990]).answer(since: ms(1_000)) == .undisturbed)
        #expect(watch(to: 1_200, presses: [900..<1_060]).answer(since: ms(1_000)) == .undisturbed)
    }

    @Test("A key during the double tap is noticed at whatever moment, also the same key twice")
    func duringTheDoubleTap() {
        for press in stride(from: 1_010, to: 1_180, by: 1) {
            #expect(watch(to: 1_200, presses: [press..<(press + 20)]).answer(since: ms(1_000)) == .disturbed)
        }
        #expect(watch(to: 1_200, presses: [900..<1_030, 1_060..<1_090]).answer(since: ms(1_000)) == .disturbed)
    }

    @Test("A key before the first press does not count against a later double tap")
    func afterAChord() {
        #expect(watch(to: 1_600, presses: [1_050..<1_100]).answer(since: ms(1_300)) == .undisturbed)
    }

    @Test("What may have been missed is not called undisturbed")
    func gaps() {
        #expect(watch(to: 1_200, presses: [], skipping: 1_050..<1_100).answer(since: ms(1_000)) == .unknown)
        #expect(watch(from: 1_060, to: 1_200, presses: []).answer(since: ms(1_000)) == .unknown)
    }

    @Test("Where macOS never shows a key, there is no answer")
    func hiddenKeys() {
        var watch = PressWatch()
        for time in stride(from: 1_000, through: 1_200, by: 10) {
            let isPress = watch.look(at: ms(time), held: [])
            #expect(!isPress)
        }
        #expect(watch.answer(since: ms(1_000)) == .unknown)
    }
}
