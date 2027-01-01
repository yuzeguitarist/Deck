// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// The window of the chat. It floats over other apps and takes the keyboard from them. It is larger
/// than what is seen of it, which leaves room for the shadow; the pointer goes through there.
class AIChatPanel: ClearGlassPanel {
    private let model: AIChatModel
    /// Takes the place of the pointer in checks.
    var onDrag: ((NSEvent) -> Void)?

    init(model: AIChatModel) {
        self.model = model
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: AIChatPlacement.barWidth, height: AIChatMetrics.barHeight)
                .insetBy(dx: -AIChatMetrics.shadowInset, dy: -AIChatMetrics.shadowInset),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        // Glass has a shadow. The system would draw another, with a dark line around where the first one fades.
        hasShadow = false
        isMovable = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        title = "Deck AI"
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// What is seen of the window, on the screen.
    var surfaceFrame: CGRect {
        get { frame.insetBy(dx: AIChatMetrics.shadowInset, dy: AIChatMetrics.shadowInset) }
        set { setFrame(newValue.insetBy(dx: -AIChatMetrics.shadowInset, dy: -AIChatMetrics.shadowInset), display: true) }
    }

    /// The room for the shadow may lie outside of the screen.
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }

    /// The fields of the history have a caret in the colour of the text, like the message field.
    override func fieldEditor(_ create: Bool, for object: Any?) -> NSText? {
        let editor = super.fieldEditor(create, for: object)
        if let text = editor as? NSTextView {
            text.insertionPointColor = AIChatColors.ink
            text.selectedTextAttributes = [.backgroundColor: AIChatColors.selection]
        }
        return editor
    }

    /// The search of the history and the name of a chat have the keyboard until the person presses something else.
    override func sendEvent(_ event: NSEvent) {
        guard event.type == .leftMouseDown else { return super.sendEvent(event) }
        press(at: event.locationInWindow) { super.sendEvent(event) }
    }

    /// `deliver` hands the press to what is under it.
    func press(at place: NSPoint, deliver: () -> Void = {}) {
        let editor = firstResponder as? NSTextView
        deliver()
        guard let editor, editor.isFieldEditor, editor === firstResponder, let field = editor.delegate as? NSView else { return }
        // The symbol in front of the text and the room around it belong to the field.
        let frame = field.convert(field.bounds, to: nil)
        let area = CGRect(x: frame.minX - 34, y: frame.minY - 8, width: frame.width + 46, height: frame.height + 16)
        if !area.contains(place) { model.endSearch() }
    }

    /// The bar has no header and is moved by whatever of it is empty.
    var isBar: Bool { !model.isExpanded }

    /// A press on something that is neither a control nor text. In the message field it means the field.
    func press(with event: NSEvent) {
        let composer = model.field.flatMap { sequence(first: $0 as NSView, next: \.superview).first { $0 is AIChatComposerView } }
        if let composer, composer.convert(composer.bounds, to: nil).contains(event.locationInWindow) { model.focusField() }
        if isBar { drag(with: event) }
    }

    /// Whether a finger moves the window. Meanwhile no button of the mouse is down.
    private(set) var isHeldByFinger = false

    /// Moves the window with a finger, which `performDrag` does not follow.
    func drag(_ phase: TouchDrag.Phase) {
        switch phase {
        case .began:
            isHeldByFinger = true
            originBeforeDrag = frame.origin
        case .moved(let distance):
            setFrameOrigin(NSPoint(x: originBeforeDrag.x + distance.width, y: originBeforeDrag.y + distance.height))
        case .ended, .cancelled:
            isHeldByFinger = false
        }
    }

    private var originBeforeDrag = NSPoint.zero

    /// Moves the window with the pointer.
    func drag(with event: NSEvent) {
        if let onDrag { onDrag(event) } else { performDrag(with: event) }
    }

    // MARK: - Keyboard

    /// Typing belongs into the message field, wherever the keyboard is.
    func typeIntoField(_ event: NSEvent) {
        guard let field = model.field, makeFirstResponder(field) else { return }
        field.keyDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let isTyping = event.modifierFlags.isDisjoint(with: [.command, .control])
        if isTyping, let typed = event.characters?.unicodeScalars.first, typed.value >= 32, typed.value < 0xF700, typed.value != 127 {
            typeIntoField(event)
        } else {
            super.keyDown(with: event)
        }
    }

    /// Escape, when nothing closer to the keyboard wanted it.
    override func cancelOperation(_ sender: Any?) {
        model.escape()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard modifiers.contains(.command), event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        return perform(event.charactersIgnoringModifiers?.lowercased() ?? "", modifiers) || super.performKeyEquivalent(with: event)
    }

    private func perform(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        switch (key, modifiers) {
        case ("w", .command): model.onClose?(true)
        case ("n", .command): model.startNew()
        case ("f", .command): model.search()
        case ("s", [.command, .control]): model.showHistory(!model.isHistoryShown)
        case (".", .command) where model.thread.isAnswering: model.thread.stop()
        case ("r", .command) where !model.thread.isAnswering: model.regenerate()
        case ("c", [.command, .shift]): model.copyLastAnswer()
        case ("\r", .command): model.confirm(.allow)
        case ("\r", [.command, .option]): model.confirm(.allowForChat)
        // There is no Edit menu in an app that lives in the menu bar.
        case ("x", .command): return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
        case ("c", .command): return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
        case ("v", .command): return pasteIntoField()
        case ("a", .command): return NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: self)
        case ("z", .command): return undo(isRedo: false)
        case ("z", [.command, .shift]): return undo(isRedo: true)
        default: return false
        }
        return true
    }

    private func pasteIntoField() -> Bool {
        // With the keyboard on a piece of the conversation, pasting means the message.
        if let text = firstResponder as? NSTextView, text.isEditable { return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) }
        model.focusField()
        model.field?.paste(nil)
        return true
    }

    private func undo(isRedo: Bool) -> Bool {
        guard let manager = firstResponder?.undoManager, isRedo ? manager.canRedo : manager.canUndo else { return false }
        if isRedo { manager.redo() } else { manager.undo() }
        return true
    }
}
