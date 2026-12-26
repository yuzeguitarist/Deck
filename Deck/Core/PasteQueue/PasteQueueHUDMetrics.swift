// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

/// Visual presentation states for the unified Paste Stack / Queue Mode HUD capsule.
nonisolated enum PasteQueueHUDDisplayState: Equatable, Sendable {
    case emptyReady
    case items(count: Int)
    case completedDone
}

/// Dynamic list viewport pinning to eliminate boomerang vertical jitter during bottom-anchored resizes.
nonisolated enum PasteQueueListPinAlignment: Equatable, Sendable {
    /// Pin rows to the top of the viewport (used when appending at the tail in `.oldestFirst`).
    case top
    /// Pin rows to the bottom of the viewport (used on Row #1 pop, discard, Undo, and `.newestFirst` prepend).
    case bottom
}

/// Deterministic, pure HUD layout metrics shared by AppKit window sizing and SwiftUI rendering.
nonisolated enum PasteQueueHUDMetrics {
    static let width: CGFloat = 316
    /// Constant outer continuous corner radius across all states (protects `BackdropBlurView`).
    static let outerCornerRadius: CGFloat = 18
    /// Concentric horizontal inset: `outerCornerRadius (18) = rowCornerRadius (12) + horizontalInset (6)`.
    static let horizontalInset: CGFloat = 6
    static let rowCornerRadius: CGFloat = 12

    static let emptyReadyHeight: CGFloat = 40
    static let completedDoneHeight: CGFloat = 40

    static let headerHeight: CGFloat = 36
    static let rowHeight: CGFloat = 32
    static let rowSpacing: CGFloat = 2
    static let maxVisibleRows: Int = 6
    /// Exposes ~10–12pt of Row #7's index numeral and text beneath the bottom fade mask.
    static let overflowPeekHeight: CGFloat = 22
    /// 5pt top breathing gap + 0.5pt hairline + 28.5pt bar for crisp bottom-right concentricity.
    static let footerHeight: CGFloat = 34
    static let screenEdgePadding: CGFloat = 20
    /// The window is this much larger than the capsule on every side. The shadow of the glass fades out in it.
    static let shadowInset: CGFloat = 48

    /// Maximum list viewport height (6 visible rows + bottom overflow peek = 224 pt).
    static let maxListHeight: CGFloat = listHeight(for: maxVisibleRows + 1)

    static func listHeight(for itemCount: Int) -> CGFloat {
        guard itemCount > 0 else { return 0 }
        let visible = min(itemCount, maxVisibleRows)
        let base = CGFloat(visible) * rowHeight + CGFloat(visible - 1) * rowSpacing
        return itemCount > maxVisibleRows ? base + overflowPeekHeight : base
    }

    static func height(for state: PasteQueueHUDDisplayState) -> CGFloat {
        switch state {
        case .emptyReady:
            return emptyReadyHeight
        case .completedDone:
            return completedDoneHeight
        case .items(let count):
            guard count > 0 else { return emptyReadyHeight }
            return headerHeight + listHeight(for: count) + footerHeight
        }
    }

    static func size(for state: PasteQueueHUDDisplayState) -> CGSize {
        CGSize(width: width, height: height(for: state))
    }
}
