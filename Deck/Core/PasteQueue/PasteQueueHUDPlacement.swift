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
}
