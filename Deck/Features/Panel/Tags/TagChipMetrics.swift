// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum TagChipMetrics {
    static let minimumScrollWidth: CGFloat = 80
    static let horizontalPadding: CGFloat = Const.space12
    static let verticalPadding: CGFloat = Const.space4
    static let textSpacing: CGFloat = Const.space4
    static let minTextWidth: CGFloat = 60
    static let dotSize: CGFloat = 8
    static let controlSize: CGFloat = 28
    /// The height of a tag, whose text is 15 points high.
    static let chipHeight: CGFloat = 15 + verticalPadding * 2
    /// How much the glass grows on each side while a finger holds it.
    static let heldGrowth = CGSize(width: 7, height: 5)
}
