// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// The field editor of the clipboard panel.
final class PanelFieldEditor: InkFieldEditor {
    private var pills: SearchRulePills?

    /// SwiftUI's fields end the app when they get another editor than their own.
    static func serves(_ field: Any?) -> Bool {
        guard let field = field as? NSTextField else { return false }
        return field is NoSelectTextField || type(of: field) == NSTextField.self
    }

    static func makePanelEditor() -> PanelFieldEditor {
        let (storage, pills) = (NSTextStorage(), SearchRulePills())
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(pills.layout)
        pills.layout.addTextContainer(container)
        let editor = PanelFieldEditor(frame: .zero, textContainer: container)
        editor.keptStorage = storage
        editor.pills = pills
        editor.prepare()
        // As wide as its text, so a search longer than the field scrolls with the insertion point.
        editor.isHorizontallyResizable = true
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.selectedTextAttributes = [.backgroundColor: selection]
        editor.markedTextAttributes = [.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: NSColor.secondaryLabelColor]
        return editor
    }

    /// A text view made from its parts does not own them.
    private var keptStorage: NSTextStorage?

    private static let selection = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.22) : NSColor(white: 0, alpha: 0.13)
    }

    override var delegate: (any NSTextViewDelegate)? {
        didSet { refreshPills() }
    }

    override var string: String {
        didSet { refreshPills() }
    }

    override func didChangeText() {
        super.didChangeText()
        refreshPills()
        noteChange()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        // Text that the field sets itself arrives without a notice, but always moves the selection.
        refreshPills()
        super.setSelectedRanges(aroundPills(ranges), affinity: affinity, stillSelecting: stillSelecting)
        if let pills, pills.isEnabled {
            pills.selection = selectedRange()
            if string == settledText, !isWriting(in: pills) { pills.openPill = nil }
            settledText = string
        }
        // The field gives its editor the system's selection color when editing begins.
        selectedTextAttributes = [.backgroundColor: Self.selection]
        insertionPointColor = .labelColor
    }

    // MARK: - Pills as one piece

    /// The text when the selection was set last. While it changes, the selection follows what is written.
    private var settledText = ""
    private var settledPills: [String: Int] = [:]
    private var isPlacing = false
    /// How often the pointer has just clicked, while it is down.
    private var clicks = 0

    override func mouseDown(with event: NSEvent) {
        clicks = event.clickCount
        // Comes back when the pointer is up again.
        super.mouseDown(with: event)
        clicks = 0
    }

    /// Puts the insertion point behind the prefix of a rule that was just put in, to write its value.
    func beginValue(at index: Int) {
        isPlacing = true
        setSelectedRange(NSRange(location: index, length: 0))
        isPlacing = false
        pills?.openPill = pills?.pieces.first { NSLocationInRange(index - 1, $0.range) }?.range.location
        noteChange()
        scrollRangeToVisible(selectedRange())
        needsDisplay = true
    }

    private func isWriting(in pills: SearchRulePills) -> Bool {
        let place = selectedRange()
        return pills.pieces.contains {
            $0.range.location == pills.openPill && place.location > $0.range.location && NSMaxRange(place) <= NSMaxRange($0.range)
        }
    }

    private func aroundPills(_ ranges: [NSValue]) -> [NSValue] {
        guard let pills, pills.isEnabled, !isPlacing, !hasMarkedText(), string == settledText, ranges.count == 1 else { return ranges }
        let (proposed, current) = (ranges[0].rangeValue, selectedRange())
        guard proposed != current else { return ranges }
        let places = pills.pieces.map(\.range)
        if clicks == 2, let piece = pills.pieces.first(where: { NSIntersectionRange($0.range, proposed).length > 0 }) {
            // A double click opens a pill again, to write another value.
            let start = NSMaxRange(piece.prefix)
            pills.openPill = piece.range.location
            return [NSValue(range: NSRange(location: start, length: NSMaxRange(piece.range) - start))]
        }
        let range = proposed.length == 0
            ? NSRange(location: SearchPillSelection.caret(
                proposed: proposed.location, previous: current.location, pills: places, isPointer: clicks > 0
            ), length: 0)
            : SearchPillSelection.selection(proposed: proposed, current: current, pills: places, isPointer: clicks > 0)
        return [NSValue(range: range)]
    }

    /// The pill that was changed is the one being written. Deleting the space behind another one leaves it closed.
    private func noteChange() {
        guard let pills, pills.isEnabled else { return }
        let caret = selectedRange().location
        let text = string as NSString
        let piece = pills.pieces.first { caret > $0.range.location && caret <= NSMaxRange($0.range) }
        if let piece, piece.range.location != pills.openPill, settledPills[text.substring(with: piece.range)] == nil {
            pills.openPill = piece.range.location
        } else if piece == nil {
            pills.openPill = nil
        }
        settledPills = Dictionary(pills.pieces.map { (text.substring(with: $0.range), $0.range.location) }) { first, _ in first }
    }

    /// What is written behind a finished pill is something else, and gets a space before it.
    private func leavePill(before text: Any) {
        let text = (text as? NSAttributedString)?.string ?? text as? String ?? ""
        guard let first = text.first, !first.isWhitespace, !hasMarkedText(), selectedRange().length == 0,
              pills?.isEnabled == true, pills?.closedPill(endingAt: selectedRange().location) != nil else { return }
        super.insertText(" ", replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        if replacementRange.location == NSNotFound || replacementRange == selectedRange() {
            leavePill(before: string)
            super.insertText(string, replacementRange: NSRange(location: NSNotFound, length: 0))
        } else {
            super.insertText(string, replacementRange: replacementRange)
        }
        // Nothing is being composed any more, which the change of the text came too early to know.
        refreshPills()
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        leavePill(before: pboard.string(forType: .string) ?? "")
        return super.readSelection(from: pboard, type: type)
    }

    override func unmarkText() {
        super.unmarkText()
        refreshPills()
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        leavePill(before: string)
        var string = string
        // Input methods underline in the system's accent color.
        if let text = string as? NSAttributedString {
            let text = NSMutableAttributedString(attributedString: text)
            text.addAttribute(.underlineColor, value: NSColor.secondaryLabelColor, range: NSRange(location: 0, length: text.length))
            string = text
        }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        refreshPills()
        if let pills, let composed = pills.composed, let piece = pills.pieces.first(where: { NSIntersectionRange($0.range, composed).length > 0 }) {
            pills.openPill = piece.range.location
        }
    }

    private func delete(_ range: NSRange) {
        var range = range
        let text = string as NSString
        if NSMaxRange(range) < text.length, text.character(at: NSMaxRange(range)) == 0x20 { range.length += 1 }
        guard shouldChangeText(in: range, replacementString: "") else { return }
        textStorage?.replaceCharacters(in: range, with: "")
        setSelectedRange(NSRange(location: range.location, length: 0))
        didChangeText()
        // The explanation of a rule goes with it.
        (delegate as? NoSelectTextField)?.onRuleHintCommit?()
    }

    /// A finished pill before or after `index`, and what lies between them, if that is only spaces.
    private func pill(nextTo index: Int, isBefore: Bool) -> NSRange? {
        guard let pills, pills.isEnabled else { return nil }
        let text = string as NSString
        var place = index
        while isBefore ? place > 0 : place < text.length, text.character(at: isBefore ? place - 1 : place) == 0x20 { place += isBefore ? -1 : 1 }
        return pills.pieces.first { isBefore ? NSMaxRange($0.range) == place : $0.range.location == place }
            .map { NSUnionRange($0.range, NSRange(location: min(place, index), length: abs(place - index))) }
    }

    /// The first press selects a finished pill, the next one deletes it.
    override func deleteBackward(_ sender: Any?) {
        guard let pills, pills.isEnabled, !hasMarkedText() else { return super.deleteBackward(sender) }
        let selected = selectedRange()
        if selected.length > 0, pills.isPill(selected) { return delete(selected) }
        if selected.length == 0, let pill = pills.closedPill(endingAt: selected.location) { return setSelectedRange(pill.range) }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        guard let pills, pills.isEnabled, !hasMarkedText() else { return super.deleteForward(sender) }
        let selected = selectedRange()
        if selected.length > 0, pills.isPill(selected) { return delete(selected) }
        if selected.length == 0, let pill = pills.pieces.first(where: { $0.range.location == selected.location }) { return setSelectedRange(pill.range) }
        super.deleteForward(sender)
    }

    override func deleteWordBackward(_ sender: Any?) {
        let selected = selectedRange()
        if selected.length == 0, !hasMarkedText(), let range = pill(nextTo: selected.location, isBefore: true) { return delete(range) }
        super.deleteWordBackward(sender)
    }

    override func deleteWordForward(_ sender: Any?) {
        let selected = selectedRange()
        if selected.length == 0, !hasMarkedText(), let range = pill(nextTo: selected.location, isBefore: false) { return delete(range) }
        super.deleteWordForward(sender)
    }

    /// As high as the text, in the middle of the line, and where the text is now: the place that the text
    /// view keeps is older than a rule that was just put in.
    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        guard let pills, pills.isEnabled else { return super.drawInsertionPoint(in: rect, color: color, turnedOn: flag) }
        let height: CGFloat = 17
        let origin = textContainerOrigin
        super.drawInsertionPoint(
            in: NSRect(
                x: max(0, origin.x + pills.insertionX(at: selectedRange().location) - 1), y: origin.y + (SearchRulePills.lineHeight - height) / 2,
                width: rect.width, height: height
            ),
            color: color, turnedOn: flag
        )
    }

    /// The text view asks to redraw the place it keeps. The field is small enough to be drawn as a whole.
    override func setNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        super.setNeedsDisplay(pills?.isEnabled == true ? bounds : rect, avoidAdditionalLayout: flag)
    }

    /// The view is wider than its line by the round end of a last pill, so the field scrolls to all of it.
    override func setConstrainedFrameSize(_ desiredSize: NSSize) {
        super.setConstrainedFrameSize(NSSize(width: desiredSize.width + (pills?.endWidth ?? 0), height: desiredSize.height))
    }

    override func scrollRangeToVisible(_ range: NSRange) {
        super.scrollRangeToVisible(range)
        // At the end of the text, also to the round end of a pill there.
        guard pills?.isEnabled == true, NSMaxRange(range) == (string as NSString).length else { return }
        scrollToVisible(NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: 1))
    }

    private func refreshPills() {
        pills?.isEnabled = (delegate as? NoSelectTextField)?.showsRules ?? false
        pills?.composed = hasMarkedText() ? markedRange() : nil
        pills?.update()
        needsDisplay = true
        (delegate as? NoSelectTextField)?.updateEdgeFade()
    }
}
