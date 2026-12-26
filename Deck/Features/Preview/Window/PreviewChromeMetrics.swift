// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum PreviewChromeMetrics {
    static let outerPadding: CGFloat = 40
    static let infoBarHeight: CGFloat = 40
    static let cornerRadius: CGFloat = 20
    /// The controls in the bar are capsules, whose ends share the center of the window's corners.
    static let actionHeight: CGFloat = 24
    static let actionHorizontalPadding: CGFloat = 10
    /// How far the content fades out above the bar.
    static let footerFade: CGFloat = 22
    static let actionHoverFill = Const.adaptiveGray(0.08, darkOpacity: 0.15)
}
