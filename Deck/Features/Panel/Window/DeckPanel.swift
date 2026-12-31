// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

final class DeckPanel: NSPanel {
    // A staged panel must stay out of the responder chain even after a modal alert closes.
    override var canBecomeKey: Bool {
        #if DEBUG
        !MainWindowController.isStaged
        #else
        true
        #endif
    }

    override var canBecomeMain: Bool { canBecomeKey }
    private lazy var panelFieldEditor = PanelFieldEditor.makePanelEditor()

    override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
        PanelFieldEditor.serves(object) ? panelFieldEditor : super.fieldEditor(createFlag, for: object)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if handleStandardEditingShortcut(event, modifiers: modifiers) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func handleStandardEditingShortcut(_ event: NSEvent, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let key = event.charactersIgnoringModifiers?.lowercased() else {
            return false
        }

        switch (key, modifiers) {
        case ("x", .command):
            return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
        case ("c", .command):
            let didCopy = NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
            if didCopy {
                ClipboardService.shared.playLocalCopyFeedback()
            }
            return didCopy
        case ("v", .command):
            if ClipboardService.shouldAvoidSynchronousUniversalClipboardRead() {
                log.warn("Deck panel paste skipped while Universal Clipboard remote payload is still resolving")
                NSSound.beep()
                return true
            }
            return DeckViewModel.shared.pasteIntoPanelEditor(firstResponder as? NSTextView, from: self)
        case ("a", .command):
            return NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: self)
        default:
            return false
        }
    }
}
