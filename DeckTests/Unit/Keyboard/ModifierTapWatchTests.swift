// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Testing

struct ModifierTapWatchTests {
    @Test("A tap that hears the keys is never called silent, in whatever order the two deliver an event")
    func healthyTap() {
        for order in 0..<(1 << 8) {
            var watch = ModifierTapWatch()
            for index in 0..<8 {
                let time = CGEventTimestamp(index + 1) * 10
                if order & (1 << index) == 0 {
                    watch.heardFromTap(at: time)
                    watch.heardFromMonitor(at: time)
                } else {
                    watch.heardFromMonitor(at: time)
                    watch.heardFromTap(at: time)
                }
                #expect(!watch.isTapSilent)
            }
        }
    }

    @Test("A silent tap is noticed with the second event, long before a double tap ends")
    func silentTap() {
        var watch = ModifierTapWatch()
        watch.heardFromMonitor(at: 10)
        #expect(!watch.isTapSilent)
        for time in [20, 30, 40] as [CGEventTimestamp] {
            watch.heardFromMonitor(at: time)
            #expect(watch.isTapSilent)
        }
    }

    @Test("A tap that was only late is trusted as soon as it has caught up, before the next event")
    func lateTap() {
        var watch = ModifierTapWatch()
        for time in [10, 20, 30, 40] as [CGEventTimestamp] { watch.heardFromMonitor(at: time) }
        for time in [10, 20, 30] as [CGEventTimestamp] {
            watch.heardFromTap(at: time)
            #expect(watch.isTapSilent)
        }
        watch.heardFromTap(at: 40)
        #expect(!watch.isTapSilent)
    }

    @Test("A tap that falls silent is noticed, and one that hears again is trusted again")
    func changes() {
        var watch = ModifierTapWatch()
        watch.heardFromTap(at: 10)
        watch.heardFromMonitor(at: 10)
        watch.heardFromMonitor(at: 20)
        #expect(!watch.isTapSilent)
        watch.heardFromMonitor(at: 30)
        #expect(watch.isTapSilent)
        watch.heardFromTap(at: 40)
        watch.heardFromMonitor(at: 40)
        #expect(!watch.isTapSilent)
    }
}
