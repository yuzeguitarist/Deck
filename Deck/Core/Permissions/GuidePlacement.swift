// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

/// Where a guide stands beside a window of System Settings. All frames have their origin at the bottom left.
nonisolated enum GuidePlacement {
    /// The column of System Settings that has the search field. The list is right of it.
    static let sidebarWidth: CGFloat = 215
    static let gap: CGFloat = 12

    /// Below the window and under its list. Where the screen ends before, at the end of the screen: there it covers least of the window.
    static func frame(size: CGSize, window: CGRect, screen: CGRect, keepFooterClear: Bool = false) -> CGRect {
        let listMinX = min(window.minX + sidebarWidth, window.midX)
        var origin = CGPoint(x: (listMinX + window.maxX - size.width) / 2, y: window.minY - gap - size.height)
        // A guide clamped to the bottom of the screen can cover the Add button.
        if keepFooterClear, window.minY - screen.minY < size.height {
            origin.y = window.maxY + gap
        }
        return CGRect(
            x: max(screen.minX, min(origin.x, screen.maxX - size.width)).rounded(),
            y: max(screen.minY, min(origin.y, screen.maxY - size.height)).rounded(),
            width: size.width, height: size.height
        )
    }
}
