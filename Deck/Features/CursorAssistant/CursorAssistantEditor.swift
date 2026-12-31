// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

struct CursorAssistantFocus: Equatable {
    let application: pid_t
    let field: AXUIElement?
    var selection: NSRange?
}

/// Access to the receiving editor. Text ranges are UTF-16 offsets in the named field.
protocol CursorAssistantEditor {
    var focus: CursorAssistantFocus? { get }
    func position(in application: pid_t) async -> CGRect
    func text(in range: NSRange, of field: AXUIElement) -> String?
    func select(_ range: NSRange, in field: AXUIElement) -> Bool
    func clearSelection(in field: AXUIElement) -> Bool
}

struct CursorAssistantSession {
    struct Trigger {
        let text: String
        let range: NSRange
        let result: TriggerMatchResult
    }

    let focus: CursorAssistantFocus
    let trigger: Trigger?

    func isCurrent(in editor: any CursorAssistantEditor) -> Bool {
        if let trigger {
            guard let field = focus.field, let text = editor.text(in: trigger.range, of: field),
                  text.utf16.elementsEqual(trigger.text.utf16) else { return false }
        }
        // The user can move the selection while the editor answers the text query.
        return editor.focus == focus
    }

    /// Only edit the original field. Selecting a range and replacing its text are separate AX operations.
    func finish(in editor: any CursorAssistantEditor) -> CursorAssistantFocus? {
        guard isCurrent(in: editor) else { return nil }
        guard let trigger else { return focus }
        guard let field = focus.field, editor.select(trigger.range, in: field) else { return nil }
        var target = focus
        target.selection = trigger.range
        let selected = CursorAssistantSession(focus: target, trigger: trigger)
        guard selected.isCurrent(in: editor), editor.clearSelection(in: field) else { return nil }
        target.selection?.length = 0
        return editor.focus == target ? target : nil
    }
}
