// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct TagSelectionCapsule: View {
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

/// The selection on its way to another tag. The edge in front leaves first and the one behind follows, so
/// the glass stretches toward the tag that was clicked and settles on it.
struct SlidingTagSelection: View {
    let frame: CGRect
    /// The width of the row of tags.
    let width: CGFloat
    let isStill: Bool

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

    var body: some View {
        let isForward = direction.isForward(to: frame.minX)
        TagSelectionCapsule()
            .frame(height: frame.height)
            .modifier(EdgeSpace(edge: .trailing, length: max(0, width - frame.maxX)))
            .animation(isStill ? nil : isForward ? Self.front : Self.back, value: width - frame.maxX)
            .modifier(EdgeSpace(edge: .leading, length: max(0, frame.minX)))
            .animation(isStill ? nil : isForward ? Self.back : Self.front, value: frame.minX)
            .frame(width: width)
            .position(x: width / 2, y: frame.midY)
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
        content.padding(edge, max(0, length))
    }
}

/// Behind the name of a tag that is being written. It is always there, so it can grow out of the add button.
struct TagEditingCapsule: View {
    var isShown = true

    var body: some View {
        TagSelectionCapsule()
            .frame(height: TagChipMetrics.chipHeight)
            .opacity(isShown ? 1 : 0)
    }
}

/// Gives way a little under the pointer.
struct TagPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
    }
}
