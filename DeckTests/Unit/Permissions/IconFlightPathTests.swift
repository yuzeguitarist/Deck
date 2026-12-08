// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Foundation
import Testing

struct IconFlightPathTests {
    private let path = IconFlightPath(start: CGRect(x: 100, y: 900, width: 72, height: 72), end: CGRect(x: 800, y: 320, width: 32, height: 32))

    private func distance(_ one: IconFlightPath.Pose, _ other: IconFlightPath.Pose) -> CGFloat {
        hypot(one.center.x - other.center.x, one.center.y - other.center.y)
    }

    @Test func goesFromTheStartToTheEnd() {
        #expect(path.pose(after: 0) == .init(center: CGPoint(x: 136, y: 936), side: 72, height: 0))
        #expect(path.pose(after: path.duration) == .init(center: CGPoint(x: 816, y: 336), side: 32, height: 0))
        #expect(path.duration > 0.55 && path.duration <= 0.85)
    }

    @Test func isOneMovementWithoutAStopOrAJump() {
        let poses = stride(from: 0.0, through: path.duration, by: 1 / 120).map(path.pose)
        let speeds = zip(poses, poses.dropFirst()).map(distance)
        guard let fastest = speeds.indices.max(by: { speeds[$0] < speeds[$1] }) else { return }
        // Faster and faster, then slower and slower.
        for index in speeds.indices.dropFirst() {
            if index <= fastest { #expect(speeds[index] >= speeds[index - 1] - 0.5) } else { #expect(speeds[index] <= speeds[index - 1] + 0.5) }
        }
        #expect(speeds[0] < 1 && distance(poses[poses.count - 2], path.pose(after: path.duration)) < 1)
        for (one, next) in zip(speeds, speeds.dropFirst()) { #expect(abs(next - one) < 3) }
    }
}
