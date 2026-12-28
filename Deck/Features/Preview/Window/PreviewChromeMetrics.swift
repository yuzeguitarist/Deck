// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
    static let actionHoverFill = Const.adaptiveGray(0.08, darkOpacity: 0.15)
}
