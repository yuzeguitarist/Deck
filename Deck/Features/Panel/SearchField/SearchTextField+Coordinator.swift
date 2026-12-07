// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import SwiftUI

extension SearchTextField {
    class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchTextField
        var isProgrammaticUpdate = false
        var isEditing = false
        var lastSelectAllToken: Int = 0
        var isInsertScheduled = false
        var lastDeleteToken: Int = 0
        private let rulePrefixes = ["app:", "date:", "type:", "lang:", "len:", "-app:", "-date:", "-type:", "-lang:", "-len:"]
        private let ruleMarkerText = String(SearchRuleToken.marker)

        init(_ parent: SearchTextField) {
            self.parent = parent
            self.lastSelectAllToken = parent.selectAllToken
            self.lastDeleteToken = parent.deleteRuleRequestToken
        }

        func controlTextDidChange(_ obj: Notification) {
            guard !isProgrammaticUpdate, let textField = obj.object as? NSTextField else { return }
            let newValue = textField.stringValue

            if let editor = textField.currentEditor() {
                let caret = editor.selectedRange.location
                if caret > 0 {
                    let insertionIndex = caret - 1
                    let ns = newValue as NSString
                    if insertionIndex < ns.length, ns.substring(with: NSRange(location: insertionIndex, length: 1)) == "/" {
                        if shouldTriggerRulePicker(at: insertionIndex, text: newValue) {
                            let updated = ns.replacingCharacters(in: NSRange(location: insertionIndex, length: 1), with: "")
                            isProgrammaticUpdate = true
                            textField.stringValue = updated
                            editor.selectedRange = NSRange(location: insertionIndex, length: 0)
                            isProgrammaticUpdate = false

                            if parent.text != updated {
                                parent.text = updated
                                parent.onTextChange()
                            }
                            parent.onRequestRulePicker(insertionIndex)
                            return
                        }
                    }
                }
            }

            guard parent.text != newValue else { return }
            parent.text = newValue
            parent.onTextChange()
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            isEditing = true
            parent.onFocusChange(true)
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            isEditing = false
            parent.onFocusChange(false)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                guard !textView.hasMarkedText() else { return false }
                if parent.text != textView.string {
                    parent.text = textView.string
                    parent.onTextChange()
                }
                DeckViewModel.shared.flushPendingSearch()
                DispatchQueue.main.async {
                    let vm = DeckViewModel.shared
                    if DeckUserDefaults.vimNavigationEnabled {
                        vm.isVimInsertModeActive = false
                    }
                    vm.focusArea = .history
                }
                return true
            }
            if isWholeFieldClearCommand(commandSelector) {
                return clearAllText(textView)
            }
            if commandSelector == #selector(NSResponder.deleteBackward(_:)) {
                return handleDeleteBackward(textView)
            }
            if commandSelector == #selector(NSResponder.deleteForward(_:)) {
                return handleDeleteForward(textView)
            }
            return false
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            guard let replacementString else { return true }
            let modifiers = NSApp.currentEvent?.modifierFlags ?? []

            if replacementString == "/" && modifiers.intersection([.command, .option, .control]).isEmpty {
                if affectedCharRange.length == 0,
                   shouldTriggerRulePicker(at: affectedCharRange.location, text: textView.string) {
                    parent.onRequestRulePicker(affectedCharRange.location)
                    return false
                }
            }

            if replacementString == " " && parent.isRuleHintVisible {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.onRuleHintCommit()
                }
            }

            return true
        }

        private func isWholeFieldClearCommand(_ commandSelector: Selector) -> Bool {
            commandSelector == #selector(NSResponder.deleteToBeginningOfLine(_:)) ||
                commandSelector == #selector(NSResponder.deleteToBeginningOfParagraph(_:))
        }

        func clearAllText(in textField: NSTextField) {
            isProgrammaticUpdate = true
            if let textView = textField.currentEditor() as? NSTextView {
                clearEditorContents(textView)
            } else if !textField.stringValue.isEmpty {
                textField.stringValue = ""
            }
            isProgrammaticUpdate = false

            syncClearedText()
        }

        private func clearAllText(_ textView: NSTextView) -> Bool {
            clearEditorContents(textView)
            syncClearedText()
            return true
        }

        private func clearEditorContents(_ textView: NSTextView) {
            let ns = textView.string as NSString
            guard ns.length > 0 else { return }
            textView.textStorage?.deleteCharacters(in: NSRange(location: 0, length: ns.length))
            textView.selectedRange = NSRange(location: 0, length: 0)
        }

        private func syncClearedText() {
            if parent.text != "" {
                parent.text = ""
                parent.onTextChange()
            }

            if parent.isRuleHintVisible {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.onRuleHintCommit()
                }
            }
        }

        private func handleDeleteBackward(_ textView: NSTextView) -> Bool {
            let sel = textView.selectedRange
            if sel.length > 0 || sel.location <= 0 { return false }
            let text = textView.string
            if let match = matchRulePrefixEnding(at: sel.location, in: text) {
                deleteRule(in: textView, prefixStart: match.start, valueStart: match.end)
                return true
            }
            return false
        }

        private func handleDeleteForward(_ textView: NSTextView) -> Bool {
            let sel = textView.selectedRange
            if sel.length > 0 { return false }
            let text = textView.string
            if let match = matchRulePrefixStarting(at: sel.location, in: text) {
                deleteRule(in: textView, prefixStart: match.start, valueStart: match.end)
                return true
            }
            return false
        }

        private func deleteRule(in textView: NSTextView, prefixStart: Int, valueStart: Int) {
            let ns = textView.string as NSString
            let range = deletionRange(in: ns, prefixStart: prefixStart, valueStart: valueStart)
            guard range.length > 0 else { return }
            textView.textStorage?.deleteCharacters(in: range)
            textView.selectedRange = NSRange(location: range.location, length: 0)

            let serialized = textView.string
            if parent.text != serialized {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.parent.text = serialized
                    self.parent.onTextChange()
                }
            }

            if parent.isRuleHintVisible {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.onRuleHintCommit()
                }
            }
        }

        func deleteRuleRequest(in textField: NSTextField, preferredIndex: Int) {
            let textView = textField.currentEditor() as? NSTextView
            let text = textView?.string ?? textField.stringValue

            let match = matchRulePrefixStarting(at: preferredIndex, in: text)
            let resolved = match ?? resolveMatchNearCaret(textView: textView, text: text)
            guard let resolved else { return }

            let ns = text as NSString
            let range = deletionRange(in: ns, prefixStart: resolved.start, valueStart: resolved.end)

            isProgrammaticUpdate = true
            if let textView {
                textView.textStorage?.deleteCharacters(in: range)
                textView.selectedRange = NSRange(location: resolved.start, length: 0)
            } else {
                let updated = ns.replacingCharacters(in: range, with: "")
                textField.stringValue = updated
            }
            isProgrammaticUpdate = false

            let updated = textView?.string ?? textField.stringValue
            if parent.text != updated {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await Task.yield()
                    if self.parent.text != updated {
                        self.parent.text = updated
                        self.parent.onTextChange()
                    }
                }
            }
        }

        private func resolveMatchNearCaret(textView: NSTextView?, text: String) -> (start: Int, end: Int)? {
            guard let textView else { return nil }
            let caret = textView.selectedRange.location
            if let match = matchRulePrefixStarting(at: caret, in: text) {
                return match
            }
            return matchRulePrefixEnding(at: caret, in: text)
        }

        private func deletionRange(in text: NSString, prefixStart: Int, valueStart: Int) -> NSRange {
            let len = text.length
            let start = min(max(prefixStart, 0), len)
            var end = min(max(valueStart, start), len)
            let whitespace = CharacterSet.whitespacesAndNewlines

            // Consume whitespace after prefix (UI may insert prefix and user hits space)
            while end < len {
                let r = text.rangeOfComposedCharacterSequence(at: end)
                let ch = text.substring(with: r)
                guard ch.unicodeScalars.allSatisfy({ whitespace.contains($0) }) else { break }
                end = r.location + r.length
            }

            // Consume value token
            while end < len {
                let r = text.rangeOfComposedCharacterSequence(at: end)
                let ch = text.substring(with: r)
                guard !ch.unicodeScalars.allSatisfy({ whitespace.contains($0) }) else { break }
                end = r.location + r.length
            }

            // Consume one trailing whitespace (optional)
            if end < len {
                let r = text.rangeOfComposedCharacterSequence(at: end)
                let ch = text.substring(with: r)
                if ch.unicodeScalars.allSatisfy({ whitespace.contains($0) }) {
                    end = r.location + r.length
                }
            }

            return NSRange(location: start, length: max(0, end - start))
        }

        private func matchRulePrefixEnding(at location: Int, in text: String) -> (start: Int, end: Int)? {
            let ns = text as NSString
            let len = ns.length
            let loc = min(max(location, 0), len)
            let markerLen = (ruleMarkerText as NSString).length

            for prefix in rulePrefixes {
                let pLen = (prefix as NSString).length
                guard loc >= pLen + markerLen else { continue }
                let prefixStart = loc - pLen
                let markerStart = prefixStart - markerLen
                guard markerStart >= 0 else { continue }

                let marker = ns.substring(with: NSRange(location: markerStart, length: markerLen))
                guard marker == ruleMarkerText else { continue }

                if markerStart > 0 {
                    let prev = ns.character(at: markerStart - 1)
                    guard let scalar = UnicodeScalar(Int(prev)),
                          CharacterSet.whitespacesAndNewlines.contains(scalar) else {
                        continue
                    }
                }

                let candidate = ns.substring(with: NSRange(location: prefixStart, length: pLen))
                if candidate == prefix {
                    return (markerStart, loc)
                }
            }
            return nil
        }

        private func matchRulePrefixStarting(at location: Int, in text: String) -> (start: Int, end: Int)? {
            let ns = text as NSString
            let len = ns.length
            let loc = min(max(location, 0), len)
            let markerLen = (ruleMarkerText as NSString).length

            for prefix in rulePrefixes {
                let pLen = (prefix as NSString).length
                guard pLen > 0 else { continue }

                // Case 1: caret at marker start
                if loc + markerLen + pLen <= len {
                    let marker = ns.substring(with: NSRange(location: loc, length: markerLen))
                    if marker == ruleMarkerText {
                        let candidate = ns.substring(with: NSRange(location: loc + markerLen, length: pLen))
                        if candidate == prefix {
                            if loc > 0 {
                                let prev = ns.character(at: loc - 1)
                                guard let scalar = UnicodeScalar(Int(prev)),
                                      CharacterSet.whitespacesAndNewlines.contains(scalar) else {
                                    continue
                                }
                            }
                            return (loc, loc + markerLen + pLen)
                        }
                    }
                }

                // Case 2: caret at prefix start (marker is right before it)
                if loc >= markerLen, loc + pLen <= len {
                    let markerStart = loc - markerLen
                    let marker = ns.substring(with: NSRange(location: markerStart, length: markerLen))
                    if marker == ruleMarkerText {
                        let candidate = ns.substring(with: NSRange(location: loc, length: pLen))
                        if candidate == prefix {
                            if markerStart > 0 {
                                let prev = ns.character(at: markerStart - 1)
                                guard let scalar = UnicodeScalar(Int(prev)),
                                      CharacterSet.whitespacesAndNewlines.contains(scalar) else {
                                    continue
                                }
                            }
                            return (markerStart, loc + pLen)
                        }
                    }
                }
            }
            return nil
        }

        func insertRulePrefix(kind: SearchRuleKind, into textField: NSTextField, at insertionIndex: Int) {
            let prefix = ruleMarkerText + kind.tokenText
            let current = textField.stringValue
            let ns = current as NSString
            let idx: Int = {
                if let editor = textField.currentEditor() {
                    return min(max(editor.selectedRange.location, 0), ns.length)
                }
                return min(max(insertionIndex, 0), ns.length)
            }()
            let updated = ns.replacingCharacters(in: NSRange(location: idx, length: 0), with: prefix)
            let prefixLen = (prefix as NSString).length

            isProgrammaticUpdate = true
            textField.stringValue = updated
            if let editor = textField.currentEditor() {
                editor.selectedRange = NSRange(location: idx + prefixLen, length: 0)
            }
            isProgrammaticUpdate = false

            if parent.text != updated {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await Task.yield()
                    if self.parent.text != updated {
                        self.parent.text = updated
                        self.parent.onTextChange()
                    }
                }
            }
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
}
