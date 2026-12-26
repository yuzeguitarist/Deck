// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// The name of a tag while it is written, as wide as the name. It takes the keyboard when it appears.
struct TagNameField: NSViewRepresentable {
    @Binding var text: String
    let onSubmit: () -> Void

    private static let font = NSFont.systemFont(ofSize: 12, weight: .medium)
    /// The cell keeps this much free on each side of its text.
    private static let cellInset: CGFloat = 2

    func makeNSView(context: Context) -> TagNameTextField {
        let field = TagNameTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Self.font
        field.textColor = .labelColor
        field.placeholderString = String(localized: "标签名")
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.stringValue = text
        return field
    }

    func updateNSView(_ field: TagNameTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true { field.stringValue = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: TagNameTextField, context: Context) -> CGSize? {
        // While an input method composes, the field knows more than the binding.
        let shown = nsView.currentEditor()?.string ?? text
        let width = max(Self.width(of: shown), Self.width(of: nsView.placeholderString ?? ""), 24)
        return CGSize(width: min(width, 220), height: ceil(Self.font.ascender - Self.font.descender + Self.font.leading))
    }

    private static func width(of text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width) + cellInset * 2 + 2
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: TagNameField

        init(_ parent: TagNameField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else { return false }
            parent.text = textView.string
            parent.onSubmit()
            return true
        }
    }
}

final class TagNameTextField: NoSelectTextField {
    override var showsRules: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The search field lets go of the keyboard in the same turn.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
            self.currentEditor()?.selectAll(nil)
        }
    }
}
