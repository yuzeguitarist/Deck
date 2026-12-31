// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import Carbon

extension CursorAssistantCheck {
    /// Opaque handles stand for separate fields. Only the string below can be edited.
    private final class Editor: CursorAssistantEditor {
        var focus: CursorAssistantFocus? = CursorAssistantFocus(
            application: 1, field: AXUIElementCreateApplication(-1), selection: NSRange(location: 11, length: 0)
        )
        var value = "text / text"
        var readable = true
        var afterSelection: (() -> Void)?
        var afterLookup: (() -> Void)?
        var afterRead: (() -> Void)?

        func position(in application: pid_t) async -> CGRect {
            afterLookup?()
            return .zero
        }

        func text(in range: NSRange, of field: AXUIElement) -> String? {
            guard readable, field == focus?.field, range.upperBound <= value.utf16.count else { return nil }
            defer { afterRead?() }
            return (value as NSString).substring(with: range)
        }

        func select(_ range: NSRange, in field: AXUIElement) -> Bool {
            guard field == focus?.field, range.upperBound <= value.utf16.count else { return false }
            focus?.selection = range
            afterSelection?()
            return true
        }

        func clearSelection(in field: AXUIElement) -> Bool {
            guard field == focus?.field, let range = focus?.selection, range.upperBound <= value.utf16.count else { return false }
            value = (value as NSString).replacingCharacters(in: range, with: "")
            focus?.selection?.length = 0
            return true
        }
    }

    static func checkEditing(_ check: (Bool, String) -> Void) async {
        // Feed the tap directly. The key event never leaves this process.
        let previous = Editor()
        let assistant = CursorAssistantService(editor: previous)
        for (code, unit) in zip([kVK_ANSI_T, kVK_ANSI_E, kVK_ANSI_X, kVK_ANSI_T], "text".utf16) {
            guard let typed = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: true) else {
                return check(false, "could not construct cursor input")
            }
            typed.keyboardSetUnicodeString(stringLength: 1, unicodeString: [unit])
            _ = assistant.handleCGEvent(type: .keyDown, event: typed)
        }
        previous.value = "Report"
        previous.focus = CursorAssistantFocus(
            application: 1, field: AXUIElementCreateApplication(-2), selection: NSRange(location: previous.value.utf16.count, length: 0)
        )
        await assistant.presentAssistant()
        check(assistant.isShowing, "no recent items at the new insertion point")
        assistant.hide()
        check(previous.value == "Report", "a keystroke in the previous field erased text at a new insertion point")

        let changes: [(String, (Editor) -> Void)] = [
            ("application", { $0.focus = CursorAssistantFocus(application: 2, field: $0.focus?.field, selection: $0.focus?.selection) }),
            ("field", { $0.focus = CursorAssistantFocus(application: 1, field: AXUIElementCreateApplication(-2), selection: $0.focus?.selection) }),
            ("insertion point", { $0.focus?.selection = NSRange(location: 4, length: 0) }),
            ("selection", { $0.focus?.selection = NSRange(location: 7, length: 4) }),
            ("text", { $0.value = "text / note" }),
            ("text access", { $0.readable = false }),
            ("focus", { $0.focus = nil })
        ]
        for (name, change) in changes {
            for select in [false, true] {
                let editor = Editor()
                let service = CursorAssistantService(editor: editor)
                var delivered = false
                service.onSelect = { _, _ in delivered = true }
                await service.presentAssistant()
                check(service.isShowing, "no items available for the cursor check")
                change(editor)
                let original = editor.value
                if select { service.selectCurrent() } else { service.hide() }
                check(editor.value == original && !delivered, "cursor assistant edited after a change of \(name)")
            }
        }

        let editor = Editor()
        let service = CursorAssistantService(editor: editor)
        var delivered: CursorAssistantFocus?
        service.onSelect = { _, target in delivered = target }
        editor.afterLookup = { [weak editor] in editor?.value = "text / note" }
        await service.presentAssistant()
        check(!service.isShowing, "a trigger changed during lookup but still opened")
        service.hide()
        editor.afterLookup = nil
        editor.value = "text / text"
        editor.afterSelection = { [weak editor] in editor?.value = "text / note" }
        await service.presentAssistant()
        service.selectCurrent()
        check(editor.value == "text / note" && delivered == nil, "a changed selection was overwritten")
        editor.afterSelection = nil

        editor.value = "note / text"
        editor.focus?.selection = NSRange(location: editor.value.utf16.count, length: 0)
        editor.afterRead = { [weak editor] in
            guard let selection = editor?.focus?.selection, selection.length > 0 else { return }
            editor?.focus?.selection = NSRange(location: 0, length: 4)
        }
        await service.presentAssistant()
        service.hide()
        check(editor.value == "note / text", "a selection made during an AX read was erased")
        editor.afterRead = nil

        let word = "multi-unit-\u{1D11E}-shortcut"
        service.addTriggerWord(word, types: [.text])
        defer { service.removeTriggerWord(word) }
        for select in [false, true] {
            editor.value = "prefix " + word.uppercased()
            editor.focus?.selection = NSRange(location: editor.value.utf16.count, length: 0)
            await service.presentAssistant()
            if select { service.selectCurrent() } else { service.hide() }
            check(editor.value == "prefix ", "the exact verified trigger was not removed")
            check(delivered == (select ? editor.focus : nil), "selection was not delivered to its original insertion point")
        }

        editor.focus = CursorAssistantFocus(application: 1, field: nil, selection: nil)
        editor.value = "Report"
        delivered = nil
        await service.presentAssistant()
        service.selectCurrent()
        check(editor.value == "Report" && delivered == editor.focus, "without AX text, keyboard selection should still paste recent items")
    }
}
#endif
