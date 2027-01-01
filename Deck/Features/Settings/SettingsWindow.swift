// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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

    private var taps: TouchMonitor?

    override var contentView: NSView? {
        didSet {
            taps = contentView.map { content in
                TouchMonitor.taps(on: content) { [weak self] in self?.press(at: $0) {} }
            }
        }
    }

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .leftMouseDown || event.type == .rightMouseDown else { return super.sendEvent(event) }
        press(at: event.locationInWindow) { super.sendEvent(event) }
    }

    /// `deliver` hands the press to what is under it.
    private func press(at place: NSPoint, deliver: () -> Void) {
        let left = editedView.flatMap { $0.bounds.contains($0.convert(place, from: nil)) ? nil : $0 }
        let navigation = SettingsNavigationState.shared
        let leaveSearch = place.x > SettingsMetrics.sidebarWidth && navigation.isSearching
        deliver()

        // A click beside a field ends its editing, unless the click has already given the keyboard to something else.
        if let left, editedView === left { _ = makeFirstResponder(nil) }
        // A click on the page also leaves the search and brings back the list of pages.
        if leaveSearch { navigation.searchQuery = "" }
        if leaveSearch || left is NSSearchField { navigation.requestSearchBlur() }
    }

    /// The field or text that has the insertion point.
    private var editedView: NSView? {
        guard let editor = firstResponder as? NSTextView, editor.isEditable else { return nil }
        return editor.delegate as? NSTextField ?? editor.enclosingScrollView ?? editor
    }

    private lazy var settingsFieldEditor = InkFieldEditor.make()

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
