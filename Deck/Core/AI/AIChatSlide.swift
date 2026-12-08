// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Where a row stands that is pushed sideways. Beyond its ends it resists, and let go there it swings
/// back like a spring, with the speed it had.
nonisolated struct AIChatSlide: Equatable, Sendable {
    private(set) var offset = 0.0
    /// How far it can go from where it begins.
    private(set) var limit = 0.0
    /// The width it is seen in. It can never be pushed out of it.
    private var room = 1.0
    /// How far it would be without resistance.
    private var pulled = 0.0
    private var velocity = 0.0
    /// The end it swings back to.
    private var goal: Double?

    private static let resistance = 0.55
    private static let response = 0.42
    private static let damping = 0.78
    private static let fastest = 4_000.0

    var isSwinging: Bool { goal != nil }

    /// Stops it where it is, for fingers that take hold of it.
    mutating func hold() {
        goal = nil
        velocity = 0
        let end = min(max(offset, 0), limit)
        let distance = min(abs(offset - end), room * 0.98)
        pulled = end + (offset < end ? -1 : 1) * room / Self.resistance * (1 / (1 - distance / room) - 1)
    }

    mutating func push(by distance: Double, in time: TimeInterval) {
        let before = offset
        pulled += distance
        let end = min(max(pulled, 0), limit)
        offset = end + (pulled < end ? -1 : 1) * room * (1 - 1 / (abs(pulled - end) * Self.resistance / room + 1))
        guard time > 0 else { return }
        let now = min(max((offset - before) / time, -Self.fastest), Self.fastest)
        velocity += (now - velocity) * 0.5
    }

    /// Lets go of it, some time after the last push. Only beyond an end there is anything left to do.
    mutating func release(after pause: TimeInterval = 0) {
        if pause > 0.06 { velocity = 0 }
        let end = min(max(offset, 0), limit)
        if offset != end { goal = end }
    }

    mutating func goToEnd() {
        velocity = 0
        if offset != limit { goal = limit }
    }

    /// What is added to the row, or taken away, can leave it beyond its end.
    mutating func fit(_ width: Double, in room: Double) {
        self.room = max(1, room)
        limit = max(0, width - room)
        if let goal { self.goal = min(goal, limit) }
    }

    /// Swings on by `time`. Returns whether there is more to come.
    mutating func advance(by time: TimeInterval) -> Bool {
        guard let goal else { return false }
        let frequency = 2 * Double.pi / Self.response
        let (friction, swing) = (frequency * Self.damping, frequency * (1 - Self.damping * Self.damping).squareRoot())
        let start = offset - goal
        let drive = (velocity + friction * start) / swing
        let (decay, wave, rise) = (exp(-friction * time), cos(swing * time), sin(swing * time))
        offset = goal + decay * (start * wave + drive * rise)
        velocity = decay * ((drive * swing - friction * start) * wave - (start * swing + friction * drive) * rise)
        guard abs(offset - goal) < 0.2, abs(velocity) < 8 else { return true }
        offset = goal
        velocity = 0
        self.goal = nil
        return false
    }
}
