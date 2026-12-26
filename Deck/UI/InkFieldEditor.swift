// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// A field editor whose insertion point and selection have the color of the text instead of the system's
/// blue. A custom insertion point color thins the system's insertion point to a hairline, so this one draws
/// its own, as wide as the usual one.
class InkFieldEditor: NSTextView {
    private static let caretWidth: CGFloat = 2

    static func make() -> InkFieldEditor {
        let editor = InkFieldEditor(usingTextLayoutManager: false)
        editor.prepare()
        return editor
    }

    final func prepare() {
        isFieldEditor = true
        insertionPointColor = .labelColor
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        var caret = rect
        caret.size.width = Self.caretWidth
        if flag {
            color.set()
            NSBezierPath(roundedRect: caret, xRadius: Self.caretWidth / 2, yRadius: Self.caretWidth / 2).fill()
        } else {
            setNeedsDisplay(caret, avoidAdditionalLayout: true)
        }
    }

    // Every redraw reaches the right edge of the wider insertion point, so none is left behind.
    override func setNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        var widened = rect
        widened.size.width += Self.caretWidth
        super.setNeedsDisplay(widened, avoidAdditionalLayout: flag)
    }
}
