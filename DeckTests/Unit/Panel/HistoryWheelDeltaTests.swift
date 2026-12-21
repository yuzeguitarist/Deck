// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

struct HistoryWheelDeltaTests {
    @Test func diagonalMotionAdvancesFromTheLeadingEdge() {
        // The old mix produced -1 pt per event, leaving the clip view pinned at zero.
        let step = HistoryWheelDelta.points(x: -24, y: 20, precise: true, inverted: false)
        #expect(6 * step == 144)
        #expect(HistoryWheelDelta.points(x: 24, y: -20, precise: true, inverted: false) == -24)
        #expect(HistoryWheelDelta.points(x: 20, y: 24, precise: true, inverted: false) == 24)
        #expect(HistoryWheelDelta.points(x: 20, y: 20, precise: true, inverted: false) == -20)
    }

    @Test func preciseMotionKeepsPointMagnitudeAndSystemDirection() {
        let samples: [CGFloat] = [-24, -20, -1, -0.25, 0, 0.25, 1, 20, 24]
        for x in samples {
            for y in samples {
                let delta = HistoryWheelDelta.points(x: x, y: y, precise: true, inverted: false)
                #expect(abs(delta) == max(abs(x), abs(y)))
                #expect(HistoryWheelDelta.points(x: -x, y: -y, precise: true, inverted: false) == -delta)
                #expect(HistoryWheelDelta.points(x: x, y: y, precise: true, inverted: true) == delta)
                if x <= 0 && y >= 0 { #expect(delta >= 0) }
            }
        }
    }

    @Test func preciseJitterCannotTriggerNewerPaging() {
        let threshold: CGFloat = 0.01
        #expect(HistoryWheelDelta.points(x: 0, y: -0.001, precise: true, inverted: false) == 0)
        #expect(HistoryWheelDelta.points(x: threshold, y: -threshold, precise: true, inverted: true) == 0)
        #expect(HistoryWheelDelta.points(x: threshold.nextUp, y: 0, precise: true, inverted: false) == -threshold.nextUp)
        #expect(HistoryWheelDelta.points(x: 0, y: -threshold.nextUp, precise: true, inverted: true) == -threshold.nextUp)
    }

    @Test func lineWheelsKeepPhysicalDirectionAndMinimumTravelOnEitherAxis() {
        for (lines, points): (CGFloat, CGFloat) in [(0.01, 0), (0.01.nextUp, 28), (0.5, 28), (1, 28), (2.5, 70)] {
            #expect(HistoryWheelDelta.points(x: 0, y: lines, precise: false, inverted: false) == points)
            #expect(HistoryWheelDelta.points(x: 0, y: -lines, precise: false, inverted: true) == points)
            #expect(HistoryWheelDelta.points(x: lines, y: 0, precise: false, inverted: true) == -points)
            #expect(HistoryWheelDelta.points(x: -lines, y: 0, precise: false, inverted: false) == points)
        }
    }

    @Test func diagonalLineMotionUsesOneAxisBeforeConversion() {
        #expect(HistoryWheelDelta.points(x: 2, y: 2, precise: false, inverted: false) == -56)
        #expect(HistoryWheelDelta.points(x: 1, y: 2, precise: false, inverted: true) == -56)
        #expect(HistoryWheelDelta.points(x: -2, y: 1, precise: false, inverted: true) == 56)
    }
}
