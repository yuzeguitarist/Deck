// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

/// Tells whether the pointer is on its way to an open submenu. The way there leads across other entries of
/// the menu, which must not close it.
///
/// The point where the pointer was a moment ago and the two near corners of the submenu make a triangle.
/// While the pointer stays in it, it is on its way. The triangle moves along with the pointer, so neither a
/// slow hand nor a detour before it matters.
nonisolated struct SubmenuAim {
    enum Course {
        case toSubmenu
        case elsewhere
        case still
    }

    /// How far back the way of the pointer is looked at, in seconds.
    static let memory = 0.1
    /// The triangle reaches this far beyond the corners of the submenu.
    static let slack: CGFloat = 24
    /// Less than this is no movement but a hand at rest.
    static let tremor: CGFloat = 2

    private var trail: [(time: Double, point: CGPoint)] = []

    mutating func move(to point: CGPoint, at time: Double) {
        while trail.count > 1, trail[1].time <= time - Self.memory { trail.removeFirst() }
        trail.append((time, point))
    }

    mutating func forget() {
        trail = []
    }

    func course(to submenu: CGRect) -> Course {
        guard let from = trail.first?.point, let now = trail.last?.point else { return .still }
        if submenu.contains(now) { return .toSubmenu }
        let step = CGVector(dx: now.x - from.x, dy: now.y - from.y)
        guard hypot(step.dx, step.dy) >= Self.tremor else { return .still }
        let edge = submenu.midX > now.x ? submenu.minX : submenu.maxX
        let distance = edge - now.x
        // Between the menu and the submenu there is a gap, which belongs to the way.
        guard abs(distance) > 0.5 else { return .toSubmenu }
        guard step.dx * distance > 0 else { return .elsewhere }
        let end = now.y + step.dy / step.dx * distance
        return end > submenu.minY - Self.slack && end < submenu.maxY + Self.slack ? .toSubmenu : .elsewhere
    }
}
