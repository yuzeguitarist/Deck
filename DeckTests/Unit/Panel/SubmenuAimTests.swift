// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Testing

@Suite("The way of the pointer to a submenu")
struct SubmenuAimTests {
    /// Beside a menu that reaches from 0 to 200, and 300 high.
    private let submenu = CGRect(x: 204, y: 0, width: 180, height: 300)

    /// Moves through `points` in `seconds` each, sixty times a second, and returns the course after every step.
    private func courses(_ points: [CGPoint], seconds: Double, to submenu: CGRect) -> [SubmenuAim.Course] {
        var aim = SubmenuAim()
        var time = 0.0
        var result: [SubmenuAim.Course] = []
        for (start, end) in zip(points, points.dropFirst()) {
            let steps = max(1, Int(seconds * 60))
            for step in 1...steps {
                let share = CGFloat(step) / CGFloat(steps)
                time += 1.0 / 60
                aim.move(to: CGPoint(x: start.x + (end.x - start.x) * share, y: start.y + (end.y - start.y) * share), at: time)
                result.append(aim.course(to: submenu))
            }
        }
        return result
    }

    @Test("A diagonal way counts however slow it is", arguments: [0.1, 0.4, 1.0])
    func diagonal(seconds: Double) {
        let way = courses([CGPoint(x: 60, y: 280), CGPoint(x: 210, y: 40)], seconds: seconds, to: submenu)
        #expect(way.dropFirst(3).allSatisfy { $0 == .toSubmenu })
    }

    @Test("Down through the entries is not on the way, also with a slight drift")
    func straightDown() {
        #expect(courses([CGPoint(x: 80, y: 280), CGPoint(x: 80, y: 100)], seconds: 0.5, to: submenu).last == .elsewhere)
        #expect(courses([CGPoint(x: 80, y: 280), CGPoint(x: 95, y: 60)], seconds: 0.5, to: submenu).last == .elsewhere)
    }

    @Test("What the pointer did before it set off does not matter")
    func detourBefore() {
        let way = courses([CGPoint(x: 190, y: 290), CGPoint(x: 90, y: 285), CGPoint(x: 206, y: 120)], seconds: 0.4, to: submenu)
        #expect(way.suffix(8).allSatisfy { $0 == .toSubmenu })
    }

    @Test("Turning away ends the way within a tenth of a second")
    func turningAway() {
        let way = courses([CGPoint(x: 60, y: 280), CGPoint(x: 140, y: 180), CGPoint(x: 60, y: 60)], seconds: 0.4, to: submenu)
        #expect(way.suffix(24 - 8).allSatisfy { $0 == .elsewhere })
    }

    @Test("A pointer at rest is not on its way, and one in the submenu has arrived")
    func restingAndArrived() {
        #expect(courses([CGPoint(x: 100, y: 200), CGPoint(x: 100.5, y: 200)], seconds: 0.4, to: submenu).last == .still)
        #expect(courses([CGPoint(x: 100, y: 200), CGPoint(x: 260, y: 150)], seconds: 0.4, to: submenu).last == .toSubmenu)
    }

    @Test("A submenu on the left is reached to the left")
    func leftSide() {
        let left = CGRect(x: -184, y: 0, width: 180, height: 300)
        #expect(courses([CGPoint(x: 150, y: 280), CGPoint(x: 10, y: 100)], seconds: 0.5, to: left).last == .toSubmenu)
        #expect(courses([CGPoint(x: 20, y: 280), CGPoint(x: 150, y: 200)], seconds: 0.5, to: left).last == .elsewhere)
    }
}
