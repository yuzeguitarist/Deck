// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Where messages are written. Return sends, unless an input method is still composing.
final class AIChatField: NSTextView, AIChatHandle {
    nonisolated static let fontSize: CGFloat = 15
    nonisolated static let line: CGFloat = 22
    /// Room at both ends of a line. The caret stands across the edge of the text, and the edge of the
    /// view would cut half of it away.
    static let caretRoom: CGFloat = 4

    /// Empty room above and below the text, which it can be scrolled into.
    var textTop: CGFloat = 0 {
        didSet {
            guard textTop != oldValue else { return }
            invalidateTextContainerOrigin()
            needsDisplay = true
            updateInsertionPointStateAndRestartTimer(false)
        }
    }
    var textBottom: CGFloat = 0
    var placeholder = "" {
        didSet {
            guard placeholder != oldValue else { return }
            needsDisplay = true
            setAccessibilityPlaceholderValue(placeholder)
        }
    }
    var onChange: (() -> Void)?
    var onSubmit: (() -> Void)?
    /// Up in an empty field.
    var onRecall: (() -> Void)?
    var onEscape: (() -> Void)?
    /// Page up and down, which turn the conversation's pages.
    var onPage: ((CGFloat) -> Void)?
    /// Takes what is pasted or dropped when it is more than a bit of text; false leaves it to the field.
    var onPaste: ((NSPasteboard) -> Bool)?

    convenience init() {
        self.init(frame: .zero)
        _ = layoutManager
        textContainer?.replaceLayoutManager(AIChatFieldLayoutManager())
        font = .systemFont(ofSize: Self.fontSize)
        textColor = AIChatColors.ink
        insertionPointColor = AIChatColors.ink
        selectedTextAttributes = [.backgroundColor: AIChatColors.selection]
        drawsBackground = false
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = Self.caretRoom
        // Its width is asked for before the field has it.
        textContainer?.widthTracksTextView = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        setAccessibilityLabel(NSLocalizedString("消息", comment: "AI chat: accessibility label of the message field"))
    }

    // MARK: - Text

    override var textContainerOrigin: NSPoint { NSPoint(x: 0, y: textTop) }

    /// Replaces the text from outside, ending a composition that is under way.
    func setText(_ text: String) {
        inputContext?.discardMarkedText()
        unmarkText()
        guard text != string else { return }
        string = text
        undoManager?.removeAllActions(withTarget: self)
        setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        didChangeText()
        scrollRangeToVisible(selectedRange())
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
        onChange?()
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        needsDisplay = true
        onChange?()
    }

    override func unmarkText() {
        super.unmarkText()
        onChange?()
    }

    /// Breaks the text into lines of `width`.
    func setColumn(_ width: CGFloat) {
        let room = width + Self.caretRoom * 2
        if let textContainer, textContainer.size.width != room { textContainer.size = NSSize(width: room, height: CGFloat.greatestFiniteMagnitude) }
    }

    /// The height of the text in lines of `width`.
    func height(in width: CGFloat) -> CGFloat {
        guard let layoutManager, let textContainer else { return Self.line }
        setColumn(width)
        layoutManager.ensureLayout(for: textContainer)
        var height = layoutManager.usedRect(for: textContainer).maxY
        if layoutManager.extraLineFragmentTextContainer != nil { height = max(height, layoutManager.extraLineFragmentRect.maxY) }
        return max(Self.line, ceil(height))
    }

    /// Whether the text needs no more than one line of `width`.
    func fitsOnOneLine(of width: CGFloat) -> Bool {
        let text = string
        guard text.utf16.count < 400, !text.contains(where: \.isNewline) else { return false }
        return (text as NSString).size(withAttributes: [.font: font ?? .systemFont(ofSize: Self.fontSize)]).width + 2 <= width
    }

    /// Brings the line of the caret out of the room below the text, where it would run out.
    override func scrollRangeToVisible(_ range: NSRange) {
        super.scrollRangeToVisible(range)
        guard range.length == 0, let clipView = enclosingScrollView?.contentView, let line = lineRect(at: range.location) else { return }
        let visible = clipView.bounds
        let top = min(max(visible.minY, line.maxY + textBottom - visible.height), max(0, line.minY - textTop))
        guard abs(top - visible.minY) > 0.5 else { return }
        clipView.scroll(to: clipView.constrainBoundsRect(NSRect(x: 0, y: top, width: visible.width, height: visible.height)).origin)
        enclosingScrollView?.reflectScrolledClipView(clipView)
    }

    private func lineRect(at position: Int) -> NSRect? {
        guard let layoutManager else { return nil }
        let isAfterLastLine = position >= (string as NSString).length && layoutManager.extraLineFragmentTextContainer != nil
        guard isAfterLastLine || layoutManager.numberOfGlyphs > 0 else { return nil }
        let glyph = min(layoutManager.glyphIndexForCharacter(at: position), layoutManager.numberOfGlyphs - 1)
        let line = isAfterLastLine ? layoutManager.extraLineFragmentRect : layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return line.offsetBy(dx: 0, dy: textTop)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText() else { return }
        let font = NSFont.systemFont(ofSize: Self.fontSize)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        (placeholder as NSString).draw(
            // Clear of the caret, which stands where the text will begin.
            with: NSRect(x: Self.caretRoom + 2, y: textTop + AIChatFieldLayoutManager.baseline, width: bounds.width - Self.caretRoom * 2 - 2, height: 0),
            options: [],
            attributes: [.font: font, .foregroundColor: AIChatColors.placeholder, .paragraphStyle: style]
        )
    }

    // MARK: - Keyboard

    override func doCommand(by selector: Selector) {
        guard !hasMarkedText() else {
            // An input method that leaves Return to the field wants to keep what it composed.
            if selector == #selector(insertNewline(_:)) { unmarkText() } else { super.doCommand(by: selector) }
            return
        }
        switch selector {
        case #selector(insertNewline(_:)):
            let modifiers = NSApp.currentEvent?.modifierFlags.intersection([.shift, .option]) ?? []
            if modifiers.isEmpty {
                onSubmit?()
            } else {
                insertNewlineIgnoringFieldEditor(nil)
            }
        case #selector(moveUp(_:)) where string.isEmpty:
            onRecall?()
        case #selector(cancelOperation(_:)), #selector(complete(_:)):
            onEscape?()
        case #selector(scrollPageUp(_:)), #selector(pageUp(_:)):
            onPage?(-1)
        case #selector(scrollPageDown(_:)), #selector(pageDown(_:)):
            onPage?(1)
        case #selector(insertTab(_:)):
            window?.selectNextKeyView(nil)
        case #selector(insertBacktab(_:)):
            window?.selectPreviousKeyView(nil)
        default:
            super.doCommand(by: selector)
        }
    }

    override func paste(_ sender: Any?) {
        // Another device's clipboard is still on its way; waiting for it would freeze the window.
        guard !ClipboardService.shouldAvoidSynchronousUniversalClipboardRead() else {
            NSSound.beep()
            return
        }
        if onPaste?(.general) != true { pasteAsPlainText(sender) }
    }

    // MARK: - Pointer

    // Files and text are dropped on the window, which makes attachments of them.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var movesWindow: Bool { string.isEmpty && (window as? AIChatPanel)?.isBar == true }

    /// An empty field has nothing to select, so the bar can be dragged by it.
    override func mouseDown(with event: NSEvent) {
        guard movesWindow, let panel = window as? AIChatPanel else {
            super.mouseDown(with: event)
            return
        }
        panel.makeFirstResponder(self)
        let start = event.locationInWindow
        while let next = panel.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            guard hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y) > 3 else { continue }
            panel.drag(with: next)
            return
        }
    }
}

/// Gives every line of the field the same height and baseline, whatever is written in it.
nonisolated final class AIChatFieldLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    static let baseline: CGFloat = {
        let font = NSFont.systemFont(ofSize: AIChatField.fontSize)
        return ((AIChatField.line - (font.ascender - font.descender)) / 2 + font.ascender).rounded()
    }()

    override init() {
        super.init()
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer,
        forGlyphRange glyphRange: NSRange
    ) -> Bool {
        lineFragmentRect.pointee.size.height = AIChatField.line
        lineFragmentUsedRect.pointee.size.height = AIChatField.line
        baselineOffset.pointee = Self.baseline
        return true
    }

    /// The empty line after a line break.
    override func setExtraLineFragmentRect(_ fragmentRect: NSRect, usedRect: NSRect, textContainer container: NSTextContainer) {
        var (fragment, used) = (fragmentRect, usedRect)
        fragment.size.height = AIChatField.line
        used.size.height = AIChatField.line
        super.setExtraLineFragmentRect(fragment, usedRect: used, textContainer: container)
    }
}
