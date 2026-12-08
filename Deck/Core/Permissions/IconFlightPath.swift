// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Foundation

/// How an icon glides from one place to another: along one arc, in one movement that begins and ends at rest. Where it is, its
/// size and its shadow all follow the same progress. With y going up.
nonisolated struct IconFlightPath {
    struct Pose: Equatable {
        var center: CGPoint
        var side: CGFloat
        /// How far it is above the ground, from 0 to 1.
        var height: CGFloat
    }

    let start: CGRect
    let end: CGRect

    /// A longer way takes a little longer.
    var duration: Double { min(0.85, 0.55 + distance / 5_000) }

    private var distance: Double { hypot(end.midX - start.midX, end.midY - start.midY) }

    func pose(after seconds: Double) -> Pose {
        let progress = Self.progress(at: seconds / duration)
        let rest = 1 - progress
        let top = CGPoint(x: (start.midX + end.midX) / 2, y: max(start.midY, end.midY) + min(110, distance * 0.14))
        return Pose(
            center: CGPoint(
                x: rest * rest * start.midX + 2 * rest * progress * top.x + progress * progress * end.midX,
                y: rest * rest * start.midY + 2 * rest * progress * top.y + progress * progress * end.midY
            ),
            side: start.width + (end.width - start.width) * progress,
            height: 4 * rest * progress
        )
    }

    /// From 0 to 1 without a jerk: speed and acceleration are nothing at both ends. It takes more time to arrive than to leave.
    static func progress(at time: Double) -> Double {
        let early = 1 - pow(1 - max(0, min(1, time)), 1.5)
        return early * early * early * (early * (early * 6 - 15) + 10)
    }
}
