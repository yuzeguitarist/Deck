// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct SearchTextField: NSViewRepresentable {
    @Binding var text: String
    @Binding var shouldFocus: Bool
    /// The keyboard belongs to the cards, so the insertion point must not stay here.
    let hasLeft: Bool
    var focusRefreshToken: Int
    var selectAllToken: Int
    @Binding var pendingRuleInsertKind: SearchRuleKind?
    var ruleInsertionIndex: Int
    var deleteRuleRequestToken: Int
    var deleteRuleIndex: Int
    var isRuleHintVisible: Bool
    var placeholder: String
    var onTextChange: () -> Void
    var onFocusChange: (Bool) -> Void
    var onRequestRulePicker: (Int) -> Void
    var onRuleHintCommit: () -> Void

    func makeNSView(context: Context) -> NoSelectTextField {
        let textField = NoSelectTextField()
        textField.delegate = context.coordinator
        textField.isBordered = false
        textField.backgroundColor = .clear
        textField.focusRingType = .none
        textField.font = NSFont.systemFont(ofSize: 14)
        textField.textColor = NSColor.textColor
        textField.searchPlaceholder = placeholder
        textField.cell?.usesSingleLineMode = true
        textField.cell?.lineBreakMode = .byTruncatingTail
        textField.cell?.isScrollable = true
        textField.onRequestRulePicker = onRequestRulePicker
        textField.onRuleHintCommit = onRuleHintCommit
        textField.onClearAllText = { [weak textField, weak coordinator = context.coordinator] in
            guard let textField else { return }
            coordinator?.clearAllText(in: textField)
        }
        textField.isRuleHintVisible = isRuleHintVisible
        return textField
    }

    func updateNSView(_ nsView: NoSelectTextField, context: Context) {
        context.coordinator.parent = self
        nsView.onRequestRulePicker = onRequestRulePicker
        nsView.onRuleHintCommit = onRuleHintCommit
        nsView.onClearAllText = { [weak nsView, weak coordinator = context.coordinator] in
            guard let nsView else { return }
            coordinator?.clearAllText(in: nsView)
        }
        nsView.isRuleHintVisible = isRuleHintVisible
        _ = focusRefreshToken
        let shouldSelectAll = context.coordinator.lastSelectAllToken != selectAllToken
        if shouldSelectAll {
            context.coordinator.lastSelectAllToken = selectAllToken
        }
        // Only update text if it differs to avoid cursor jumps. What an input method is composing is not in
        // the query yet. Only a query that something else has changed may replace it, or leaving the field.
        let isComposing = shouldFocus && (nsView.currentEditor() as? NSTextView)?.hasMarkedText() == true
        if nsView.stringValue != text, !(isComposing && text == context.coordinator.writtenText) {
            context.coordinator.isProgrammaticUpdate = true
            nsView.discardMarkedTextIfNeeded()
            nsView.stringValue = text
            // After text update, move cursor to end if editing
            if let editor = nsView.currentEditor() {
                // NSTextView selectedRange is a UTF-16 index; String.count counts grapheme clusters.
                let length = (nsView.stringValue as NSString).length
                editor.selectedRange = NSRange(location: length, length: 0)
                editor.scrollRangeToVisible(editor.selectedRange)
            }
            context.coordinator.isProgrammaticUpdate = false
        }

        if let kind = pendingRuleInsertKind, !context.coordinator.isInsertScheduled {
            context.coordinator.isInsertScheduled = true
            DispatchQueue.main.async {
                context.coordinator.insertRulePrefix(kind: kind, into: nsView, at: ruleInsertionIndex)
                DispatchQueue.main.async {
                    pendingRuleInsertKind = nil
                    context.coordinator.isInsertScheduled = false
                }
            }
        }

        if context.coordinator.lastDeleteToken != deleteRuleRequestToken {
            context.coordinator.lastDeleteToken = deleteRuleRequestToken
            context.coordinator.deleteRuleRequest(in: nsView, preferredIndex: deleteRuleIndex)
        }

        if shouldFocus {
            if !context.coordinator.isEditing {
                nsView.shouldMoveCursorToEnd = true
                DispatchQueue.main.async { [weak nsView, weak coordinator = context.coordinator] in
                    guard let nsView, coordinator?.parent.shouldFocus == true else { return }
                    nsView.window?.makeFirstResponder(nsView)
                }
            }
        } else {
            nsView.shouldMoveCursorToEnd = false
            if hasLeft, nsView.currentEditor() != nil {
                DispatchQueue.main.async { [weak nsView, weak coordinator = context.coordinator] in
                    // Only what this field still has: another one may have taken the keyboard since.
                    guard let nsView, coordinator?.parent.hasLeft == true, let editor = nsView.currentEditor(),
                          nsView.window?.firstResponder === editor else { return }
                    nsView.window?.makeFirstResponder(nil)
                }
            }
        }

        if shouldSelectAll {
            nsView.shouldMoveCursorToEnd = false
            DispatchQueue.main.async { [weak nsView] in
                guard let nsView else { return }
                nsView.window?.makeFirstResponder(nsView)
                if let editor = nsView.currentEditor() {
                    editor.selectAll(nil)
                } else {
                    nsView.selectText(nil)
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

}
