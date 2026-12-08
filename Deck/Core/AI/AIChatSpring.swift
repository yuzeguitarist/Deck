// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Foundation

/// Moves the chat window to where it belongs like a spring that does not swing back. A new target
/// while it is on its way bends the way; it does not start over.
nonisolated struct AIChatSpring: Equatable, Sendable {
    struct Place: Equatable, Sendable {
        var frame: CGRect
        /// The middle of the message field, which is not the window's when the history is beside it.
        var center: CGFloat
        /// The height of the message field.
        var field: CGFloat
        /// Where the text of the field begins, from its top left corner.
        var text: CGPoint

        fileprivate var vector: SIMD8<Double> {
            SIMD8(frame.minX, frame.minY, frame.width, frame.height, center, field, text.x, text.y)
        }
    }

    private(set) var place: Place
    var target: Place
    private var velocity = SIMD8<Double>.zero
    /// How fast it is: 2π over this is the spring's frequency.
    private let response: Double

    /// For a window that opens or folds up.
    static let opening = 0.36
    /// For a field that gets another line. It may not be behind what is typed.
    static let typing = 0.24

    init(from place: Place, to target: Place, response: Double = opening) {
        self.place = place
        self.target = target
        self.response = response
    }

    /// Goes on by `time`. Returns whether it has arrived.
    mutating func advance(by time: TimeInterval) -> Bool {
        let frequency = 2 * Double.pi / response
        let distance = place.vector - target.vector
        let pull = velocity + frequency * distance
        let decay = exp(-frequency * time)
        let remaining = (distance + pull * time) * decay
        velocity = (velocity - frequency * time * pull) * decay
        guard max(remaining.max(), -remaining.min()) > 0.4 || max(velocity.max(), -velocity.min()) > 12 else {
            place = target
            velocity = .zero
            return true
        }
        let new = target.vector + remaining
        place = Place(frame: CGRect(x: new[0], y: new[1], width: new[2], height: new[3]), center: new[4], field: new[5], text: CGPoint(x: new[6], y: new[7]))
        return false
    }
}
