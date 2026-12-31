// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum PreviewChromeMetrics {
    static let outerPadding: CGFloat = 40
    static let infoBarHeight: CGFloat = 40
    /// The bar and two lines of text above it, over which the blur grows.
    static let footerHeight: CGFloat = infoBarHeight + 28
    static let cornerRadius: CGFloat = 20
    /// The controls in the bar are capsules, whose ends share the center of the window's corners.
    static let actionHeight: CGFloat = 24
    static let actionHorizontalPadding: CGFloat = 10
    /// The same distance to both edges, so a control at the end of a bar shares the center of the window's corner.
    static let actionInset = (infoBarHeight - actionHeight) / 2
    static let iconSize: CGFloat = 16
    /// The same for an icon.
    static let iconInset = (infoBarHeight - iconSize) / 2
    static let actionHoverFill = Const.adaptiveGray(0.08, darkOpacity: 0.15)

    /// The ends of a content that fills the window, below a bar of this height at the top.
    static func scrollEnds(top: CGFloat, rest: CGFloat = footerHeight) -> ScrollEnds {
        ScrollEnds(
            // Without a bar the corner of the window would cut off the scroll bar.
            top: .init(rest: top, scrollers: max(top, cornerRadius / 2), blur: top),
            bottom: .init(rest: rest, scrollers: infoBarHeight, blur: footerHeight)
        )
    }
}
