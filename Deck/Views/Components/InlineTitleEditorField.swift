// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

struct InlineTitleEditorField: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    let placeholder: String
    let fontSize: CGFloat
    let alignment: NSTextAlignment
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> TitleEditorTextField {
        let textField = TitleEditorTextField()
        textField.delegate = context.coordinator
        textField.isBordered = false
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.backgroundColor = .clear
        textField.focusRingType = .none
        textField.font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        textField.textColor = .labelColor
        textField.alignment = alignment
        textField.placeholderString = placeholder
        textField.cell?.usesSingleLineMode = true
        textField.cell?.lineBreakMode = .byTruncatingTail
        textField.cell?.isScrollable = true
        return textField
    }

    func updateNSView(_ nsView: TitleEditorTextField, context: Context) {
        context.coordinator.parent = self
        nsView.font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        nsView.alignment = alignment
        nsView.placeholderString = placeholder

        if nsView.stringValue != text {
            context.coordinator.isProgrammaticUpdate = true
            nsView.discardMarkedTextIfNeeded()
            nsView.stringValue = text
            if let editor = nsView.currentEditor() {
                let length = (text as NSString).length
                editor.selectedRange = NSRange(location: length, length: 0)
                context.coordinator.ensureEditorSelectionVisible(in: editor)
            }
            context.coordinator.isProgrammaticUpdate = false
        }

        if isFocused {
            nsView.shouldMoveCursorToEnd = !text.isEmpty
            if !context.coordinator.isEditing {
                DispatchQueue.main.async { [weak nsView] in
                    guard let nsView else { return }
                    nsView.window?.makeFirstResponder(nsView)
                }
            }
        } else {
            nsView.shouldMoveCursorToEnd = false
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: InlineTitleEditorField
        var isProgrammaticUpdate = false
        var isEditing = false

        init(_ parent: InlineTitleEditorField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            isEditing = true
            if let textField = obj.object as? NSTextField,
               let editor = textField.currentEditor() as? NSTextView {
                let caretLocation = (parent.text as NSString).length
                if !editor.hasMarkedText() {
                    editor.setSelectedRange(NSRange(location: caretLocation, length: 0))
                }
                ensureEditorSelectionVisible(in: editor)
            }
            if !parent.isFocused {
                parent.isFocused = true
            }
        }

        func controlTextDidChange(_ obj: Notification) {
            guard !isProgrammaticUpdate, let textField = obj.object as? NSTextField else { return }
            let newValue = textField.stringValue
            if let editor = textField.currentEditor() {
                ensureEditorSelectionVisible(in: editor)
            }
            if parent.text != newValue {
                parent.text = newValue
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            isEditing = false
            if parent.isFocused {
                parent.isFocused = false
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                if textView.hasMarkedText() {
                    return false
                }
                parent.onSubmit()
                return true
            }

            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }

            return false
        }

        func ensureEditorSelectionVisible(in editor: NSText) {
            guard let textView = editor as? NSTextView else { return }
            let markedRange = textView.markedRange()
            if markedRange.location != NSNotFound, markedRange.length > 0 {
                textView.scrollRangeToVisible(markedRange)
            } else {
                textView.scrollRangeToVisible(textView.selectedRange())
            }
        }
    }
}
