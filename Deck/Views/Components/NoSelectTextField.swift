// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import SwiftUI

/// Custom NSTextField that doesn't select all text when focused
class NoSelectTextField: NSTextField {
    var shouldMoveCursorToEnd = false
    var onRequestRulePicker: ((Int) -> Void)?
    var onRuleHintCommit: (() -> Void)?
    var onClearAllText: (() -> Void)?
    var isRuleHintVisible: Bool = false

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
