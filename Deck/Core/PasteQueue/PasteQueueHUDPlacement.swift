// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

/// Where the capsule of the paste queue may stand.
nonisolated enum PasteQueueHUDPlacement {
    /// The place closest to `origin` where a capsule of `size` is whole on one of the screens.
    static func origin(closestTo origin: CGPoint, size: CGSize, on screens: [CGRect]) -> CGPoint {
        screens
            .map { screen in
                CGPoint(
                    x: max(screen.minX, min(origin.x, screen.maxX - size.width)),
                    y: max(screen.minY, min(origin.y, screen.maxY - size.height))
                )
            }
            .min { hypot($0.x - origin.x, $0.y - origin.y) < hypot($1.x - origin.x, $1.y - origin.y) } ?? origin
    }

    /// Clamps `origin` inside the display that already contains it when that display can fit `size`,
    /// preventing upward growth near the top of a lower monitor from jumping onto a vertically stacked
    /// upper monitor. Falls back to `origin(closestTo:size:on:)` when no display contains `origin`.
    static func origin(anchoredAt origin: CGPoint, size: CGSize, on screens: [CGRect]) -> CGPoint {
        if let anchoredScreen = screens.first(where: {
            $0.contains(origin) && size.width <= $0.width && size.height <= $0.height
        }) {
            return CGPoint(
                x: max(anchoredScreen.minX, min(origin.x, anchoredScreen.maxX - size.width)),
                y: max(anchoredScreen.minY, min(origin.y, anchoredScreen.maxY - size.height))
            )
        }
        return Self.origin(closestTo: origin, size: size, on: screens)
    }

    /// Default bottom-right placement inset from a screen's visible frame.
    static func defaultOrigin(
        for size: CGSize,
        on visibleFrame: CGRect,
        padding: CGFloat = PasteQueueHUDMetrics.screenEdgePadding
    ) -> CGPoint {
        CGPoint(
            x: visibleFrame.maxX - size.width - padding,
            y: visibleFrame.minY + padding
        )
    }

    /// Bottom-anchored frame for `state` grown upward from `anchor` and clamped onto the closest screen.
    ///
    /// Keeping `anchor.y` constant while height increases naturally grows upward in AppKit's bottom-up
    /// coordinates; near the top edge, clamping shifts the frame down to avoid the menu bar, and shrinking
    /// restores the original `anchor.y` seamlessly without mutating the persisted anchor.
    static func frame(
        for state: PasteQueueHUDDisplayState,
        anchoredAt anchor: CGPoint,
        on screens: [CGRect]
    ) -> CGRect {
        let size = PasteQueueHUDMetrics.size(for: state)
        let clampedOrigin = origin(anchoredAt: anchor, size: size, on: screens)
        return CGRect(origin: clampedOrigin, size: size)
    }
}
