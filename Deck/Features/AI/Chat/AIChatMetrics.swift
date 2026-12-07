// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

/// Measures of the chat window. Its corners, the message field and the round buttons in it share
/// their centres: 28 outside, 22 for the field 6 points in, 16 for a button 6 points into the field.
enum AIChatMetrics {
    static let cornerRadius = Const.panelCornerRadius
    static let fieldInset: CGFloat = 6
    static let fieldRadius = cornerRadius - fieldInset
    static let buttonInset: CGFloat = 12
    static let buttonSize = (cornerRadius - buttonInset) * 2

    /// The bar with one line of text.
    static let barHeight = buttonSize + buttonInset * 2
    static let headerHeight = buttonSize + buttonInset * 2

    /// Room in the window around what is seen of it. The shadow of the glass ends 44 points away.
    static let shadowInset: CGFloat = 48

    /// Text of the conversation keeps this distance from the window's edges.
    static let textInset: CGFloat = 28
    static let columnWidth = AIChatPlacement.barWidth
    static let itemSpacing: CGFloat = 22
    /// Of messages, code, tables and results.
    static let blockRadius: CGFloat = 18
    static let sectionSpacing: CGFloat = 12
}
