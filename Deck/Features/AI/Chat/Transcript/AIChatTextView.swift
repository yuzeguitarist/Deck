// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Text of the conversation: selectable, never edited. The empty space beside its lines is not text.
class AIChatTextView: NSTextView {
    /// Where the text begins.
    var start = NSPoint.zero {
        didSet { if start != oldValue { invalidateTextContainerOrigin() } }
    }

    /// Incremented whenever `replaceText` mutates `textStorage` so layout caches invalidate cleanly.
    var textMutationVersion: UInt64 = 0

    convenience init(layoutManager: NSLayoutManager) {
        self.init(frame: .zero)
        // Asking for the layout manager makes the view use TextKit 1, whose layout manager can be replaced.
        _ = self.layoutManager
        textContainer?.replaceLayoutManager(layoutManager)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        selectedTextAttributes = [.backgroundColor: AIChatColors.selection]
        linkTextAttributes = [
            .underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: AIChatColors.underline, .cursor: NSCursor.pointingHand
        ]
    }

    override var textContainerOrigin: NSPoint { start }

    /// Replaces the text from `start` on, touching as little of what is already laid out as it can.
    func replaceText(from start: Int, with text: NSAttributedString) {
        guard let textStorage else { return }
        let common = Self.commonPrefix(of: textStorage, from: start, and: text)
        let range = NSRange(location: start + common, length: textStorage.length - start - common)
        guard range.length > 0 || common < text.length else { return }
        textStorage.beginEditing()
        textStorage.replaceCharacters(in: range, with: text.attributedSubstring(from: NSRange(location: common, length: text.length - common)))
        textStorage.endEditing()
        textMutationVersion &+= 1
        invalidateIntrinsicContentSize()
    }

    private static func commonPrefix(of old: NSAttributedString, from start: Int, and new: NSAttributedString) -> Int {
        let length = min(old.length - start, new.length)
        let (oldText, newText) = (old.string as NSString, new.string as NSString)
        var position = 0
        while position < length {
            var (oldRange, newRange) = (NSRange(), NSRange())
            let oldAttributes = old.attributes(at: start + position, effectiveRange: &oldRange)
            let newAttributes = new.attributes(at: position, effectiveRange: &newRange)
            guard (oldAttributes as NSDictionary).isEqual(to: newAttributes) else { break }
            let end = min(length, NSMaxRange(oldRange) - start, NSMaxRange(newRange))
            while position < end, oldText.character(at: start + position) == newText.character(at: position) { position += 1 }
            if position < end { break }
        }
        guard position > 0, position < newText.length else { return max(0, position) }
        // Not in the middle of an emoji.
        return newText.rangeOfComposedCharacterSequence(at: position).location
    }

    // MARK: - Pointer

    private func isOverText(_ location: NSPoint) -> Bool {
        guard let layoutManager, let textContainer, layoutManager.numberOfGlyphs > 0 else { return false }
        let point = NSPoint(x: location.x - start.x, y: location.y - start.y)
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
        return layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            .insetBy(dx: -10, dy: -3)
            .contains(point)
    }

    override func mouseDown(with event: NSEvent) {
        if isOverText(convert(event.locationInWindow, from: nil)) {
            super.mouseDown(with: event)
        } else {
            setSelectedRange(NSRange(location: selectedRange().location, length: 0))
            (window as? AIChatPanel)?.press(with: event)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        if isOverText(convert(event.locationInWindow, from: nil)) {
            super.mouseMoved(with: event)
        } else {
            NSCursor.arrow.set()
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        if isOverText(convert(event.locationInWindow, from: nil)) {
            super.cursorUpdate(with: event)
        } else {
            NSCursor.arrow.set()
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Keyboard

    /// Typing goes to the message field, wherever the selection is.
    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control])
        if modifiers.isEmpty, let typed = event.characters?.unicodeScalars.first, typed.value >= 32, typed.value < 0xF700, typed.value != 127,
           let panel = window as? AIChatPanel {
            panel.typeIntoField(event)
        } else {
            super.keyDown(with: event)
        }
    }
}
