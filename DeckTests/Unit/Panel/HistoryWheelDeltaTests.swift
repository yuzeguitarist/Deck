// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

struct HistoryWheelDeltaTests {
    @Test func diagonalMotionAdvancesFromTheLeadingEdge() {
        // The old mix produced -1 pt per event, leaving the clip view pinned at zero.
        let step = HistoryWheelDelta.points(x: -24, y: 20, precise: true)
        #expect(6 * step == 144)
        #expect(HistoryWheelDelta.points(x: 24, y: -20, precise: true) == -24)
        #expect(HistoryWheelDelta.points(x: 20, y: 24, precise: true) == -24)
        #expect(HistoryWheelDelta.points(x: 20, y: 20, precise: true) == -20)
        #expect(HistoryWheelDelta.points(x: 20, y: -20, precise: true) == -20)
    }

    @Test func precisionChangesDistanceButNeverDirection() {
        let sizes: [CGFloat] = [0.001, 0.01.nextDown, 0.01, 0.01.nextUp, 0.25, 1.nextDown, 1, 1.nextUp, 20, 24]
        let samples = [0] + sizes + sizes.map { -$0 }
        for x in samples {
            for y in samples {
                let points = HistoryWheelDelta.points(x: x, y: y, precise: true)
                let lines = HistoryWheelDelta.points(x: x, y: y, precise: false)
                let magnitude = max(abs(x), abs(y))
                if magnitude <= 0.01 {
                    #expect(points == 0)
                    #expect(lines == 0)
                    continue
                }
                #expect(abs(points) == magnitude)
                #expect(abs(lines) == max(1, magnitude) * 28)
                #expect(points.sign == lines.sign)
                #expect(HistoryWheelDelta.points(x: -x, y: -y, precise: true) == -points)
                #expect(HistoryWheelDelta.points(x: -x, y: -y, precise: false) == -lines)
                if abs(x) == magnitude { #expect(points == -x) }
                else { #expect(points == -y) }
            }
        }
    }

    @Test func preciseJitterCannotTriggerNewerPaging() {
        let threshold: CGFloat = 0.01
        #expect(HistoryWheelDelta.points(x: 0, y: -0.001, precise: true) == 0)
        #expect(HistoryWheelDelta.points(x: threshold, y: -threshold, precise: true) == 0)
        #expect(HistoryWheelDelta.points(x: threshold.nextUp, y: 0, precise: true) == -threshold.nextUp)
        #expect(HistoryWheelDelta.points(x: 0, y: -threshold.nextUp, precise: true) == threshold.nextUp)
    }

    @Test func verticalWheelFollowsNativeHorizontalDirectionForBothUnits() {
        // Compare equal distances after unit conversion, starting with AppKit's signed values.
        for sign: CGFloat in [-1, 1] {
            let native = HistoryWheelDelta.points(x: sign * 28, y: 0, precise: true)
            #expect(native == -sign * 28)
            #expect(HistoryWheelDelta.points(x: 0, y: sign, precise: false) == native)
            #expect(HistoryWheelDelta.points(x: 0, y: sign * 28, precise: true) == native)
        }
    }

    @Test func lineWheelsKeepSystemDirectionAndMinimumTravelOnEitherAxis() {
        for (lines, points): (CGFloat, CGFloat) in [(0.01, 0), (0.01.nextUp, 28), (0.5, 28), (1, 28), (2.5, 70)] {
            #expect(HistoryWheelDelta.points(x: 0, y: lines, precise: false) == -points)
            #expect(HistoryWheelDelta.points(x: 0, y: -lines, precise: false) == points)
            #expect(HistoryWheelDelta.points(x: lines, y: 0, precise: false) == -points)
            #expect(HistoryWheelDelta.points(x: -lines, y: 0, precise: false) == points)
        }
    }

    @Test func diagonalLineMotionUsesOneAxisBeforeConversion() {
        #expect(HistoryWheelDelta.points(x: 2, y: 2, precise: false) == -56)
        #expect(HistoryWheelDelta.points(x: 2, y: -2, precise: false) == -56)
        #expect(HistoryWheelDelta.points(x: 1, y: 2, precise: false) == -56)
        #expect(HistoryWheelDelta.points(x: -2, y: 1, precise: false) == 56)
    }
}
