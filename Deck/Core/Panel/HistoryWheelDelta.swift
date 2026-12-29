// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum HistoryWheelDelta {
    /// Change in the horizontal clip origin. A tie keeps AppKit's horizontal motion.
    static func points(x: CGFloat, y: CGFloat, precise: Bool) -> CGFloat {
        let delta = abs(x) >= abs(y) ? x : y
        let magnitude = abs(delta)
        // Even a tiny negative delta would trigger newer-page loading in the tail window.
        guard magnitude > 0.01 else { return 0 }

        // A slow physical detent can arrive as a fraction of a line, on either axis.
        let pointsPerLine: CGFloat = 28
        let distance = precise ? magnitude : max(1, magnitude) * pointsPerLine
        // AppKit already applied the scrolling preference. The clip origin moves opposite to the delta.
        return copysign(distance, -delta)
    }
}
