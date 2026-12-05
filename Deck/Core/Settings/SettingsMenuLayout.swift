// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

/// Where a settings menu opens. Coordinates grow downward, as in SwiftUI.
///
/// The menu opens under its button when it fits, above it when only that fits, and otherwise
/// as close to the button as the area allows, over it. Only a menu taller than the area scrolls.
/// It never leaves `bounds`.
nonisolated enum SettingsMenuLayout {
    enum Alignment: Equatable, Sendable {
        /// The menu's left edge follows the button's left edge.
        case leading
        /// The menu's right edge follows the button's right edge.
        case trailing
    }

    struct Placement: Equatable, Sendable {
        var frame: CGRect
        /// The menu lies above the button, or over it on the side with more room above.
        var opensUpward: Bool
        /// The menu is shorter than its content and scrolls.
        var scrolls: Bool
    }

    /// - Parameters:
    ///   - anchor: frame of the button the menu belongs to.
    ///   - content: natural size of the menu.
    ///   - bounds: the area the menu has to stay inside.
    ///   - gap: space between the button and the menu.
    ///   - alignment: which edge of the button the menu lines up with.
    ///   - offset: horizontal shift away from that edge, so the menu's text lines up with the button's.
    static func place(
        anchor: CGRect,
        content: CGSize,
        bounds: CGRect,
        gap: CGFloat,
        alignment: Alignment,
        offset: CGFloat = 0
    ) -> Placement {
        guard bounds.width > 0, bounds.height > 0 else {
            return Placement(frame: CGRect(origin: bounds.origin, size: .zero), opensUpward: false, scrolls: false)
        }

        let width = max(0, min(content.width, bounds.width))
        let preferredX: CGFloat
        switch alignment {
        case .leading:
            preferredX = anchor.minX + offset
        case .trailing:
            preferredX = anchor.maxX - width - offset
        }
        let x = clamp(preferredX, lower: bounds.minX, upper: bounds.maxX - width)

        let height = max(0, min(content.height, bounds.height))
        let spaceBelow = bounds.maxY - (anchor.maxY + gap)
        let spaceAbove = (anchor.minY - gap) - bounds.minY
        let y: CGFloat
        let upward: Bool
        if height <= spaceBelow {
            y = anchor.maxY + gap
            upward = false
        } else if height <= spaceAbove {
            y = anchor.minY - gap - height
            upward = true
        } else {
            // Too tall for either side: start on the roomier side and let the area push it over the button.
            upward = spaceAbove > spaceBelow
            y = upward ? anchor.minY - gap - height : anchor.maxY + gap
        }

        // Also keeps a button partly outside the area from pulling its menu out of it.
        let containedY = clamp(y, lower: bounds.minY, upper: bounds.maxY - height)
        return Placement(
            frame: CGRect(x: x, y: containedY, width: width, height: height),
            opensUpward: upward,
            scrolls: height < content.height
        )
    }

    private static func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        guard upper >= lower else { return lower }
        return min(max(value, lower), upper)
    }
}
