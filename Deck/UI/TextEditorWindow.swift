// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// A window that edits a text and looks like the preview of an item. There is one at a time. It asks before
/// changes are lost, and stays open when they can't be saved.
@MainActor
final class TextEditorWindow: NSObject, NSWindowDelegate {
    static let shared = TextEditorWindow()

    private static let size = NSSize(width: 520, height: 300)
    private var window: NSWindow?
    private var model: TextEditorModel?
    private var onClose: (() -> Void)?

    var isOpen: Bool { window?.isVisible == true }

    func contains(_ point: NSPoint) -> Bool {
        window?.frame.contains(point) == true
    }

    /// `name` and `icon` say at the bottom what is edited. `place` gives the window's origin for its size, `level`
    /// puts it above the window it belongs to, `save` answers whether the text was saved and `onClose` follows the
    /// window's end, saved or not.
    func show(
        name: String, icon: NSImage?, text: String, monospaced: Bool = false,
        place: ((NSSize) -> NSPoint)? = nil, level: NSWindow.Level = .normal,
        save: @escaping (String) async -> Bool, onClose: (() -> Void)? = nil
    ) {
        if let window, model?.canClose == false {
            // Unsaved changes stay until the person decides about them.
            window.makeKeyAndOrderFront(nil)
            NSSound.beep()
            return
        }
        window?.close()

        let model = TextEditorModel(original: text, save: save)
        let window = EditorWindow(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 380, height: 220)
        window.level = level
        window.delegate = self
        let content = NSHostingView(rootView: TextEditorView(name: name, icon: icon, monospaced: monospaced, model: model) { [weak window] in
            window?.performClose(nil)
        })
        content.safeAreaRegions = []
        content.sizingOptions = []
        // SwiftUI resizes a window whose content view is its own.
        let container = NSView(frame: NSRect(origin: .zero, size: Self.size))
        content.frame = container.bounds
        content.autoresizingMask = [.width, .height]
        container.addSubview(content)
        window.contentView = container
        if let place {
            window.setFrameOrigin(place(Self.size))
        } else {
            window.center()
        }
        model.close = { [weak window] in window?.close() }
        self.window = window
        self.model = model
        self.onClose = onClose

        #if DEBUG
        if MemOptIsolation.isActive {
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.orderFrontRegardless()
            return
        }
        #endif
        NSApp.activate(ignoringOtherApps: true)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            window.makeKeyAndOrderFront(nil)
            return
        }
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
        }
    }

    /// Closes the window if its text is as it was.
    @discardableResult
    func closeIfUnchanged() -> Bool {
        guard let window else { return true }
        guard model?.canClose != false else { return false }
        window.close()
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let model, !model.canClose else { return true }
        guard !model.isSaving else { return false }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("你要保存对此文本所做的更改吗？", comment: "Text editor: question before closing with unsaved changes")
        alert.informativeText = NSLocalizedString("如果不保存，你更改的内容将会丢失。", comment: "Text editor: what happens to unsaved changes")
        alert.addButton(withTitle: NSLocalizedString("保存", comment: "Save"))
        alert.addButton(withTitle: NSLocalizedString("取消", comment: "Cancel"))
        let discard = alert.addButton(withTitle: NSLocalizedString("不保存", comment: "Text editor: close without saving"))
        discard.hasDestructiveAction = true
        alert.beginSheetModal(for: sender) { response in
            switch response {
            case .alertFirstButtonReturn: model.submit()
            case .alertThirdButtonReturn: model.close?()
            default: break
            }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        window?.contentView = nil
        window = nil
        model = nil
        let onClose = onClose
        self.onClose = nil
        onClose?()
    }
}

/// What the text is and what has happened to it.
@MainActor
@Observable
private final class TextEditorModel {
    private(set) var savedText: String
    private let save: (String) async -> Bool
    @ObservationIgnored weak var textView: NSTextView?
    @ObservationIgnored var close: (() -> Void)?
    private(set) var canSave = false
    private(set) var isSaving = false
    private var isChanged = false
    var canClose: Bool { !isChanged && !isSaving }

    init(original: String, save: @escaping (String) async -> Bool) {
        self.savedText = original
        self.save = save
    }

    func textDidChange() {
        guard let text = textView?.string else { return }
        isChanged = text.utf8.count != savedText.utf8.count || !text.utf8.elementsEqual(savedText.utf8)
        canSave = isChanged && text.contains { !$0.isWhitespace }
    }

    func submit() {
        guard canSave, !isSaving, let text = textView?.string else { return }
        isSaving = true
        Task {
            let saved = await save(text)
            isSaving = false
            guard saved else {
                let alert = NSAlert()
                alert.messageText = NSLocalizedString("无法保存文本", comment: "Text editor: the text could not be saved")
                alert.informativeText = NSLocalizedString("此记录可能已被删除。", comment: "Text editor: why the text could not be saved")
                if let window = textView?.window {
                    alert.beginSheetModal(for: window) { _ in }
                } else {
                    alert.runModal()
                }
                return
            }
            savedText = text
            textDidChange()
            if canClose { close?() }
        }
    }
}

/// There is no Edit menu in an app that lives in the menu bar, so the window takes the editing keys itself.
private final class EditorWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let action: Selector? = switch (key, modifiers) {
        case ("x", .command): #selector(NSText.cut(_:))
        case ("c", .command): #selector(NSText.copy(_:))
        case ("v", .command): #selector(NSText.paste(_:))
        case ("a", .command): #selector(NSResponder.selectAll(_:))
        case ("z", .command): Selector(("undo:"))
        case ("z", [.command, .shift]): Selector(("redo:"))
        case ("f", .command): #selector(NSTextView.performFindPanelAction(_:))
        default: nil
        }
        if let action {
            if action == #selector(NSTextView.performFindPanelAction(_:)) {
                let item = NSMenuItem()
                item.tag = NSTextFinder.Action.showFindInterface.rawValue
                return NSApp.sendAction(action, to: nil, from: item)
            }
            return NSApp.sendAction(action, to: nil, from: self)
        }
        if (key, modifiers) == ("w", .command) {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        performClose(nil)
    }
}

private struct TextEditorView: View {
    let name: String
    let icon: NSImage?
    let monospaced: Bool
    let model: TextEditorModel
    let cancel: () -> Void

    private static let barHeight: CGFloat = 52

    var body: some View {
        ZStack(alignment: .bottom) {
            PlainTextEditor(monospaced: monospaced, bottomInset: Self.barHeight, model: model)

            VStack(spacing: 0) {
                // Text that runs under the buttons fades out, as in previews.
                LinearGradient(colors: [Color(nsColor: .windowBackgroundColor).opacity(0), Color(nsColor: .windowBackgroundColor)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 20)
                HStack(spacing: Const.space8) {
                    if let icon {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 18, height: 18)
                    }
                    Text(name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)

                    Spacer(minLength: Const.space16)

                    Button(NSLocalizedString("取消", comment: "Cancel"), action: cancel)
                        .buttonStyle(SettingsButtonStyle())
                    Button(NSLocalizedString("保存", comment: "Save")) { model.submit() }
                        .buttonStyle(SettingsButtonStyle(role: .primary))
                        .keyboardShortcut("s", modifiers: .command)
                        .disabled(!model.canSave || model.isSaving)
                }
                .padding(.leading, 20)
                .padding(.trailing, Const.space12)
                .frame(height: Self.barHeight)
                .background(Color(nsColor: .windowBackgroundColor))
            }
            .allowsHitTesting(true)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .background {
            // ⌘Return saves as well as ⌘S.
            Button("") { model.submit() }
                .keyboardShortcut(.return, modifiers: .command)
                .hidden()
        }
    }
}

/// Plain text without substitutions, so that code and addresses stay as they are typed.
private struct PlainTextEditor: NSViewRepresentable {
    let monospaced: Bool
    let bottomInset: CGFloat
    let model: TextEditorModel

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        textView.defaultParagraphStyle = style
        textView.typingAttributes[.paragraphStyle] = style
        textView.font = monospaced ? .monospacedSystemFont(ofSize: 13, weight: .regular) : .systemFont(ofSize: 14)
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.selectedTextAttributes = [.backgroundColor: NSColor.labelColor.withAlphaComponent(0.15)]
        // The text starts at the same distance from the edge as the icon below it.
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainerInset = NSSize(width: 20, height: 20)
        textView.string = model.savedText
        textView.textStorage?.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: (model.savedText as NSString).length))
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        model.textView = textView
        DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private let model: TextEditorModel

        init(model: TextEditorModel) {
            self.model = model
        }

        func textDidChange(_ notification: Notification) {
            model.textDidChange()
        }
    }
}
