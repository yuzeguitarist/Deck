// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Custom NSTextField that doesn't select all text when focused
class NoSelectTextField: NSTextField {
    var shouldMoveCursorToEnd = false
    var onRequestRulePicker: ((Int) -> Void)?
    var onRuleHintCommit: (() -> Void)?
    var onClearAllText: (() -> Void)?
    var isRuleHintVisible: Bool = false

    /// Whether search rules in the text are drawn as pills.
    var showsRules: Bool { true }
    /// Shown in an empty search field. The system's own placeholder is drawn by the field editor, at another
    /// height than the text.
    var searchPlaceholder = "" {
        didSet {
            setAccessibilityPlaceholderValue(searchPlaceholder)
            needsDisplay = true
        }
    }
    private var showedPlaceholder = true

    override class var cellClass: AnyClass? {
        get { SearchFieldCell.self }
        set {}
    }

    // MARK: - Fading edges

    private static let fadeWidth: CGFloat = 18
    private var edgeFade: CAGradientLayer?
    private var lastWidth: CGFloat = 0
    private var scrollObserver: NSObjectProtocol?

    deinit {
        MainActor.assumeIsolated { scrollObserver.map(NotificationCenter.default.removeObserver) }
    }

    override var stringValue: String {
        didSet { updateEdgeFade() }
    }

    override func layout() {
        super.layout()
        // A field that changes its width goes back to the beginning of its text.
        if showsRules, abs(bounds.width - lastWidth) > 0.5, let editor = currentEditor() {
            editor.scrollRangeToVisible(editor.selectedRange)
        }
        lastWidth = bounds.width
        updateEdgeFade()
    }

    override func textDidBeginEditing(_ notification: Notification) {
        super.textDidBeginEditing(notification)
        observeScrolling()
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        scrollObserver.map(NotificationCenter.default.removeObserver)
        scrollObserver = nil
        updateEdgeFade()
    }

    /// The clip view that the text moves in while it is edited.
    private var editedClip: NSClipView? { (currentEditor() as? NSTextView)?.superview as? NSClipView }

    private func observeScrolling() {
        guard scrollObserver == nil, let clip = editedClip else { return }
        clip.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateEdgeFade() }
        }
    }

    /// Lets a search that is longer than its field fade out where it goes on, instead of cutting it off.
    func updateEdgeFade() {
        let showsPlaceholder = (currentEditor()?.string ?? stringValue).isEmpty
        if showsPlaceholder != showedPlaceholder {
            showedPlaceholder = showsPlaceholder
            needsDisplay = true
        }
        guard showsRules, bounds.width > Self.fadeWidth * 2 else {
            layer?.mask = nil
            return
        }
        observeScrolling()
        let shown = editedClip?.bounds ?? bounds
        let width = SearchRulePills.width(of: (currentEditor() as? NSTextView)?.string ?? stringValue)
        var isCutLeft = editedClip != nil && shown.minX > 1
        var isCutRight = width > shown.maxX + 1
        // The insertion point is never faded.
        if let editor = currentEditor() as? NSTextView, let window, editor.selectedRange().length == 0 {
            let caret = editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)
            let x = convert(window.convertPoint(fromScreen: caret.origin), from: nil).x
            if x < Self.fadeWidth { isCutLeft = false }
            if x > bounds.width - Self.fadeWidth { isCutRight = false }
        }
        guard isCutLeft || isCutRight else {
            layer?.mask = nil
            return
        }
        let fade = edgeFade ?? CAGradientLayer()
        edgeFade = fade
        let share = Self.fadeWidth / bounds.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        (fade.startPoint, fade.endPoint) = (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5))
        fade.colors = [isCutLeft ? 0 : 1, 1, 1, isCutRight ? 0 : 1].map { NSColor.black.withAlphaComponent($0).cgColor }
        fade.locations = [0, NSNumber(value: share), NSNumber(value: 1 - share), 1]
        fade.frame = bounds
        layer?.mask = fade
        CATransaction.commit()
    }

    func discardMarkedTextIfNeeded() {
        inputContext?.discardMarkedText()

        guard let editor = currentEditor() as? NSTextView else { return }
        let markedRange = editor.markedRange()
        guard markedRange.location != NSNotFound, markedRange.length > 0 else { return }

        if editor.shouldChangeText(in: markedRange, replacementString: "") {
            editor.textStorage?.replaceCharacters(in: markedRange, with: "")
            editor.didChangeText()
        }

        let clampedLocation = min(markedRange.location, (editor.string as NSString).length)
        editor.setSelectedRange(NSRange(location: clampedLocation, length: 0))
        editor.unmarkText()
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result && shouldMoveCursorToEnd {
            // Delay to ensure the field editor is set up
            DispatchQueue.main.async { [weak self] in
                guard let self = self, let editor = self.currentEditor() else { return }
                // NSTextView selectedRange is a UTF-16 index; String.count counts grapheme clusters.
                let length = (self.stringValue as NSString).length
                editor.selectedRange = NSRange(location: length, length: 0)
            }
        }
        return result
    }

    override func keyDown(with event: NSEvent) {
        if isControlU(event) {
            onClearAllText?()
            return
        }

        if event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           event.characters == "/" {
            if let editor = currentEditor() as? NSTextView {
                let sel = editor.selectedRange
                if sel.length == 0, shouldTriggerRulePicker(at: sel.location, text: editor.string) {
                    onRequestRulePicker?(sel.location)
                    return
                }
            } else {
                // NSTextView selection indices are UTF-16 based.
                let location = (stringValue as NSString).length
                if shouldTriggerRulePicker(at: location, text: stringValue) {
                    onRequestRulePicker?(location)
                    return
                }
            }
        }

        super.keyDown(with: event)

        if isRuleHintVisible,
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           event.characters == " " {
            DispatchQueue.main.async { [weak self] in
                self?.onRuleHintCommit?()
            }
        }
    }

    private func isControlU(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .option, .control, .shift]) == .control &&
            event.charactersIgnoringModifiers?.lowercased() == "u"
    }

    private func shouldTriggerRulePicker(at insertionIndex: Int, text: String) -> Bool {
        if insertionIndex <= 0 { return true }
        let ns = text as NSString
        let len = ns.length
        if insertionIndex > len { return false }
        let prevRange = ns.rangeOfComposedCharacterSequence(at: insertionIndex - 1)
        let prev = ns.substring(with: prevRange)
        return prev.unicodeScalars.allSatisfy { CharacterSet.whitespacesAndNewlines.contains($0) }
    }
}
