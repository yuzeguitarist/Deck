// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

class SettingsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }

        if modifiers == .command {
            switch key {
            case "w":
                close()
                return true
            case "f":
                if let searchField = contentView?.superview.flatMap(Self.firstSearchField(in:)) {
                    _ = makeFirstResponder(searchField)
                    return true
                }
            case "[":
                if #available(macOS 26.0, *), contentViewController is SettingsContentController {
                    SettingsNavigationState.shared.goBack()
                    return true
                }
            case "]":
                if #available(macOS 26.0, *), contentViewController is SettingsContentController {
                    SettingsNavigationState.shared.goForward()
                    return true
                }
            case "a":
                return NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: self)
            case "c":
                return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
            case "v":
                return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
            case "x":
                return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
            case "z":
                return NSApp.sendAction(NSSelectorFromString("undo:"), to: nil, from: self)
            default:
                break
            }
        }

        if modifiers == [.command, .shift], key == "z" {
            return NSApp.sendAction(NSSelectorFromString("redo:"), to: nil, from: self)
        }

        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        let isMouseDown = event.type == .leftMouseDown || event.type == .rightMouseDown
        let blurSearch = isMouseDown && isEditingSearch(outside: event)
        let navigation = SettingsNavigationState.shared
        let leaveSearch = isMouseDown && event.locationInWindow.x > SettingsMetrics.sidebarWidth && navigation.isSearching
        super.sendEvent(event)

        // Clicking outside the search field drops its focus; clicking the content area also exits search and restores the sidebar list.
        if leaveSearch {
            navigation.searchQuery = ""
        }
        if blurSearch || leaveSearch {
            navigation.requestSearchBlur()
            // macOS 14 has no searchFocused; fall back to AppKit.
            if #unavailable(macOS 15.0) {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isEditingSearch(outside: nil) else { return }
                    _ = self.makeFirstResponder(nil)
                }
            }
        }
    }

    private func isEditingSearch(outside event: NSEvent?) -> Bool {
        guard let editor = firstResponder as? NSTextView,
              let searchField = editor.delegate as? NSSearchField else { return false }
        guard let event else { return true }
        return !searchField.bounds.contains(searchField.convert(event.locationInWindow, from: nil))
    }

    private lazy var settingsFieldEditor = SettingsFieldEditor.make()

    // Text fields get an insertion point in the text color (black/white) instead of the system blue accent.
    // Secure fields keep the system's own editor: it hides what is typed and turns on secure input.
    override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
        guard object is NSTextField, !(object is NSSecureTextField) else { return super.fieldEditor(createFlag, for: object) }
        return settingsFieldEditor
    }

    // Fields and the search field draw no blue focus ring (the insertion point already shows focus).
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if let textField = responder as? NSTextField, textField.isEditable {
            textField.focusRingType = .none
        }
        return super.makeFirstResponder(responder)
    }

    private static func firstSearchField(in view: NSView) -> NSSearchField? {
        if let searchField = view as? NSSearchField {
            return searchField
        }
        for subview in view.subviews {
            if let found = firstSearchField(in: subview) {
                return found
            }
        }
        return nil
    }
}
