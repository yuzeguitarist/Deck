// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Testing

struct GuidePlacementTests {
    private let screen = CGRect(x: 0, y: 70, width: 1512, height: 880)
    private let size = CGSize(width: 440, height: 72)

    @Test func standsBelowTheWindowUnderItsList() {
        let window = CGRect(x: 300, y: 300, width: 720, height: 600)
        let frame = GuidePlacement.frame(size: size, window: window, screen: screen)
        #expect(frame.maxY == window.minY - GuidePlacement.gap)
        #expect(abs(frame.midX - (window.minX + GuidePlacement.sidebarWidth + window.maxX) / 2) <= 1)
    }

    @Test func standsAtTheEndOfTheScreenWhereThereIsNoRoomBelow() {
        let window = CGRect(x: 300, y: 85, width: 720, height: 600)
        #expect(GuidePlacement.frame(size: size, window: window, screen: screen).minY == screen.minY)
    }

    @Test func addButtonStaysReachableWhenThereIsNoRoomBelow() {
        for height: CGFloat in [600, 850] {
            let window = CGRect(x: 300, y: 85, width: 720, height: height)
            let frame = GuidePlacement.frame(size: size, window: window, screen: screen, keepFooterClear: true)
            #expect(screen.contains(frame))
            #expect(frame.minY >= window.midY)
        }
    }

    @Test(arguments: [
        CGRect(x: -400, y: 300, width: 720, height: 600),
        CGRect(x: 1300, y: 300, width: 720, height: 600),
        CGRect(x: 300, y: -500, width: 720, height: 600),
        CGRect(x: 300, y: 900, width: 720, height: 600)
    ])
    func staysOnTheScreen(window: CGRect) {
        #expect(screen.contains(GuidePlacement.frame(size: size, window: window, screen: screen)))
    }
}
