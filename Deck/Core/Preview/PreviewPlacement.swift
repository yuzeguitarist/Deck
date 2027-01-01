// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

/// Where a preview stands beside a window that may be anywhere.
nonisolated enum PreviewPlacement {
    /// Between the preview and the window.
    static let gap: CGFloat = 10
    /// Between the preview and the edges of the screen.
    static let margin: CGFloat = 8

    /// On the side with more room, at the height of the window, and whole on the screen that the window is on. Where the screen has
    /// less room than the preview would like, the preview is smaller.
    static func frame(for size: CGSize, beside window: CGRect, on screens: [CGRect]) -> CGRect {
        func shared(_ screen: CGRect) -> CGFloat {
            let part = screen.intersection(window)
            return part.isNull ? 0 : part.width * part.height
        }
        guard let screen = screens.max(by: { shared($0) < shared($1) })?.insetBy(dx: margin, dy: margin) else {
            return CGRect(origin: CGPoint(x: window.maxX + gap, y: window.midY - size.height / 2), size: size)
        }
        let (left, right) = (window.minX - gap - screen.minX, screen.maxX - window.maxX - gap)
        let width = min(size.width, max(left, right)), height = min(size.height, screen.height)
        return CGRect(
            x: left > right ? window.minX - gap - width : window.maxX + gap,
            y: min(max(window.midY - height / 2, screen.minY), screen.maxY - height),
            width: width, height: height
        )
    }
}
