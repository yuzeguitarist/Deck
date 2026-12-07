// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Searches the history. The keyboard works the list below from here.
struct AIChatSearchField: NSViewRepresentable {
    let model: AIChatModel

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.textColor = AIChatColors.ink
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.placeholderAttributedString = NSAttributedString(
            string: NSLocalizedString("搜索对话", comment: "AI chat history: search field"),
            attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: AIChatColors.placeholder]
        )
        field.delegate = context.coordinator
        model.searchField = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        // Not while an input method composes: its text is in the field only.
        let isComposing = (field.currentEditor() as? NSTextView)?.hasMarkedText() ?? false
        if !isComposing, field.stringValue != model.history.query { field.stringValue = model.history.query }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        private let model: AIChatModel

        init(model: AIChatModel) {
            self.model = model
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            if (field.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
            model.history.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveDown(_:)): model.history.moveHighlight(by: 1)
            case #selector(NSResponder.moveUp(_:)): model.history.moveHighlight(by: -1)
            case #selector(NSResponder.insertNewline(_:)): model.openHighlighted()
            case #selector(NSResponder.deleteToBeginningOfLine(_:)) where model.history.highlighted != nil: model.deleteHighlighted()
            case #selector(NSResponder.cancelOperation(_:)): model.leaveSearch()
            default: return false
            }
            return true
        }
    }
}
