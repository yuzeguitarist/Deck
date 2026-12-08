// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

/// Where the text of the message field goes. A short message stands between the buttons; a longer
/// one, or one with something attached, gets the rows above them. The buttons never move.
struct AIChatComposerLayout: Equatable {
    static let textInset: CGFloat = 20
    /// Above the first row of text when nothing else stands there.
    static let topInset: CGFloat = 16
    /// Where a text between the buttons begins.
    static let lineInset = AIChatMetrics.buttonInset + AIChatMetrics.buttonSize + 8
    static let editingHeight: CGFloat = 40
    static let attachmentsHeight: CGFloat = 44
    /// Between the text, what stands above it and the buttons below it.
    static let gap: CGFloat = 10
    private static let lineLimit: CGFloat = 10

    var height: CGFloat
    /// What stands above the text: the message that is edited, and what is attached.
    var extrasHeight: CGFloat
    /// Measured from the top left corner.
    var text: CGRect
    /// The height of all of the text. More than that of its place is scrolled.
    var textHeight: CGFloat
    /// The room between the buttons.
    var lineWidth: CGFloat
    var modelWidth: CGFloat

    var isScrolling: Bool { textHeight > text.height + 1 }

    /// - Parameters:
    ///   - hasHistoryButton: Whether the way to the history is offered beside the model. It takes room from the text.
    ///   - fitsOnOneLine: Whether the text fits on one line of a width.
    ///   - textHeight: The height of the text in a width.
    init(
        width: CGFloat, modelWidth: CGFloat, hasHistoryButton: Bool, hasAttachments: Bool, isEditing: Bool,
        fitsOnOneLine: (CGFloat) -> Bool, textHeight: (CGFloat) -> CGFloat
    ) {
        self.modelWidth = modelWidth
        let inset = AIChatMetrics.buttonInset
        let button = AIChatMetrics.buttonSize
        let line = AIChatField.line
        lineWidth = width - Self.lineInset - 8 - (hasHistoryButton ? button + 4 : 0) - modelWidth - 4 - button - inset
        if !hasAttachments, !isEditing, fitsOnOneLine(lineWidth) {
            height = AIChatMetrics.barHeight
            extrasHeight = 0
            text = CGRect(x: Self.lineInset, y: (height - line) / 2, width: lineWidth, height: line)
            self.textHeight = line
            return
        }
        extrasHeight = (isEditing ? Self.editingHeight : 0) + (hasAttachments ? Self.attachmentsHeight : 0)
        let top = extrasHeight > 0 ? extrasHeight + Self.gap : Self.topInset
        let column = width - Self.textInset * 2
        self.textHeight = textHeight(column)
        text = CGRect(x: Self.textInset, y: top, width: column, height: min(self.textHeight, line * Self.lineLimit))
        height = text.maxY + Self.gap + button + inset
    }
}
