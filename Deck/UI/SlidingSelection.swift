// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The glass behind the selected item of a row.
struct SelectionCapsule: View {
    var body: some View {
        Group {
            if #available(macOS 26.0, *) {
                Color.clear.glassEffect(.regular, in: .capsule)
            } else {
                Capsule()
                    .fill(.thinMaterial)
                    .overlay {
                        Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 1)
                    }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The selection on its way to another item of a row. The edge in front leaves first and the one behind follows,
/// so the glass stretches toward the item that was clicked and settles on it.
struct SlidingSelection: View {
    let frame: CGRect
    let isStill: Bool
    /// Whether a finger holds the glass, which then stays close to it.
    var isHeld = false

    /// Which way the glass goes has to be known in the same update that moves it.
    private final class Direction {
        private var last: CGFloat?
        private(set) var isForward = true

        func isForward(to position: CGFloat) -> Bool {
            if let last, abs(position - last) > 0.5 { isForward = position > last }
            last = position
            return isForward
        }
    }

    @State private var direction = Direction()

    private static let front = Animation.spring(response: 0.24, dampingFraction: 0.86)
    private static let back = Animation.spring(response: 0.38, dampingFraction: 0.86)
    private static let heldFront = Animation.interactiveSpring(response: 0.12, dampingFraction: 0.9)
    private static let heldBack = Animation.interactiveSpring(response: 0.2, dampingFraction: 0.9)

    var body: some View {
        let (front, back) = isHeld ? (Self.heldFront, Self.heldBack) : (Self.front, Self.back)
        let isForward = direction.isForward(to: frame.minX)
        // Both edges count from the start of the row, whose length may change.
        SelectionCapsule()
            .frame(height: frame.height)
            .animation(isStill ? nil : Self.front, value: frame.height)
            .modifier(EdgeSpace(edge: .leading, length: frame.minX))
            .animation(isStill ? nil : isForward ? back : front, value: frame.minX)
            .modifier(EdgeSpace(edge: .trailing, length: -frame.maxX))
            .animation(isStill ? nil : isForward ? front : back, value: frame.maxX)
            .frame(width: 0)
            .position(x: 0, y: frame.midY)
    }
}

/// The space at one edge, which moves on its own.
private struct EdgeSpace: ViewModifier, Animatable {
    let edge: Edge.Set
    var length: CGFloat

    var animatableData: CGFloat {
        get { length }
        set { length = newValue }
    }

    func body(content: Content) -> some View {
        content.padding(edge, length)
    }
}
