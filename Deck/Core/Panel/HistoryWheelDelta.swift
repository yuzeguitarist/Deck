// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum HistoryWheelDelta {
    /// Change in the horizontal clip origin. A tie keeps AppKit's horizontal motion.
    static func points(x: CGFloat, y: CGFloat, precise: Bool, inverted: Bool) -> CGFloat {
        // Even a tiny negative delta would trigger newer-page loading in the tail window.
        guard max(abs(x), abs(y)) > 0.01 else { return 0 }
        let horizontal = abs(x) >= abs(y)
        if precise {
            return horizontal ? -x : y
        }

        // Keep physical wheel direction stable when macOS inverts vertical scrolling.
        let verticalLines = inverted ? -y : y
        let lines = horizontal ? -x : verticalLines
        // A slow physical detent can arrive as a fraction of a line, on either axis.
        let pointsPerLine: CGFloat = 28
        return copysign(max(1, abs(lines)) * pointsPerLine, lines)
    }
}
