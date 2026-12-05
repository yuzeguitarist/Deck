// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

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

/// The legacy settings shell lets SwiftUI manage the split view; AppKit still enforces the minimum window size.
final class LegacySettingsWindow: SettingsWindow, NSWindowDelegate {
    static let minimumFrameSize = NSSize(width: 700, height: 460)
    private weak var sidebarItem: NSSplitViewItem?
    private var collapseObservation: NSKeyValueObservation?
    private var sidebarSearchAccessory: NSViewController?

    func keepSidebarExpanded(_ item: NSSplitViewItem) {
        guard sidebarItem !== item else { return }
        sidebarItem = item
        // Keep observing even if the sidebar subtree is removed while collapsed.
        collapseObservation = item.observe(\.isCollapsed, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                guard let item = self?.sidebarItem, item.isCollapsed else { return }
                item.isCollapsed = false
            }
        }
        if #available(macOS 26.0, *) {
            let accessory = LegacySettingsSearchAccessory()
            sidebarSearchAccessory = accessory
            item.addTopAlignedAccessoryViewController(accessory)
        }
    }

    override var minSize: NSSize {
        get { Self.clampedSize(super.minSize) }
        set { super.minSize = Self.clampedSize(newValue) }
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var boundedFrame = frameRect
        boundedFrame.size = Self.clampedSize(frameRect.size)
        boundedFrame.origin.y = frameRect.maxY - boundedFrame.height
        super.setFrame(boundedFrame, display: flag)
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        Self.clampedSize(frameSize)
    }

    private static func clampedSize(_ size: NSSize) -> NSSize {
        NSSize(
            width: max(size.width, minimumFrameSize.width),
            height: max(size.height, minimumFrameSize.height)
        )
    }
}

final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()
    
    private init() {
        let window: SettingsWindow
        let contentRect = NSRect(x: 0, y: 0, width: Const.settingWidth, height: Const.settingHeight)
        let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        if #available(macOS 27.0, *) {
            window = SettingsWindow(contentRect: contentRect, styleMask: styleMask, backing: .buffered, defer: false)
        } else {
            let legacyWindow = LegacySettingsWindow(contentRect: contentRect, styleMask: styleMask, backing: .buffered, defer: false)
            legacyWindow.delegate = legacyWindow
            window = legacyWindow
        }

        window.title = "Deck 设置"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 700, height: 460)
        window.maxSize = NSSize(width: 1280, height: 1000)
        window.collectionBehavior = [.moveToActiveSpace]

        super.init(window: window)
        installContent(in: window)
        window.center()
        installTextEditingAppearanceObserver()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: window
        )
    }

    // MARK: - Content lifetime

    /// The settings UI holds timers (permission polling, LAN status, interface scans)
    /// and a large view tree. It is released a few seconds after the window closes
    /// and rebuilt on the next show.
    private static let contentReleaseDelay: TimeInterval = 5
    private var hasContent = false
    private var contentReleaseWork: DispatchWorkItem?

    private func installContent(in window: NSWindow) {
        if #available(macOS 27.0, *) {
            let content = SettingsContentController(navigation: .shared)
            window.contentViewController = content
            window.toolbarStyle = .unified
            window.toolbar = content.makeToolbar()
            window.setContentSize(NSSize(width: Const.settingWidth, height: Const.settingHeight))
        } else {
            // NSHostingView as contentView lets SwiftUI bridge the native toolbar and search field.
            let hostingView = NSHostingView(rootView: SettingsView().environmentObject(SettingsNavigationState.shared))
            hostingView.sizingOptions = []
            window.contentView = hostingView
        }
        hasContent = true
    }

    private func ensureContent() {
        contentReleaseWork?.cancel()
        contentReleaseWork = nil
        guard !hasContent, let window else { return }
        let frame = window.frame
        installContent(in: window)
        window.setFrame(frame, display: false)
    }

    @objc private func windowWillClose(_ notification: Notification) {
        contentReleaseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let window = self.window, !window.isVisible, self.hasContent else { return }
            window.toolbar = nil
            window.contentViewController = nil
            window.contentView = nil
            self.hasContent = false
        }
        contentReleaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.contentReleaseDelay, execute: work)
    }

    /// Sheets and popovers presented by the settings window are separate windows, so a notification keeps cursor color and focus ring consistent.
    private func installTextEditingAppearanceObserver() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(textSelectionDidChange(_:)),
            name: NSTextView.didChangeSelectionNotification,
            object: nil
        )
    }

    @objc private func textSelectionDidChange(_ notification: Notification) {
        guard let textView = notification.object as? NSTextView,
              textView.isFieldEditor,
              let window = textView.window,
              isSettingsWindowFamily(window) else { return }
        if textView.insertionPointColor != .labelColor {
            textView.insertionPointColor = .labelColor
        }
        if let textField = textView.delegate as? NSTextField, textField.focusRingType != .none {
            textField.focusRingType = .none
            textField.noteFocusRingMaskChanged()
        }
    }

    /// Whether the event comes from the settings window or its attached windows (sheets, overlays, popovers).
    func ownsEventWindow(_ candidate: NSWindow?) -> Bool {
        guard let candidate else { return false }
        return isSettingsWindowFamily(candidate)
    }

    private func isSettingsWindowFamily(_ candidate: NSWindow) -> Bool {
        guard let window else { return false }
        return candidate === window
            || candidate.sheetParent === window
            || candidate.parent === window
            || (candidate.className.contains("Popover") && candidate.parent?.parent === window)
    }
    
    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }
    
    func toggleWindow() {
        if let window = window {
            if window.isVisible {
                window.close()
            } else {
                ensureContent()
                window.center()
                window.makeKeyAndOrderFront(nil)
                _ = NSRunningApplication.current.activate(options: [.activateAllWindows])
            }
        }
    }

    func showWindow() {
        guard let window else { return }
        ensureContent()
        if !window.isVisible {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        _ = NSRunningApplication.current.activate(options: [.activateAllWindows])
    }

    func showWindow(selecting tab: SettingsTab) {
        SettingsNavigationState.shared.selectedTab = tab
        showWindow()
    }
}

/// The settings window's field editor. A custom insertion point color thins the system's
/// insertion point to a hairline, so this one draws its own, as wide as the usual one.
private final class SettingsFieldEditor: NSTextView {
    private static let caretWidth: CGFloat = 2

    static func make() -> SettingsFieldEditor {
        let editor = SettingsFieldEditor(usingTextLayoutManager: false)
        editor.isFieldEditor = true
        editor.insertionPointColor = .labelColor
        return editor
    }

    override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
        var caret = rect
        caret.size.width = Self.caretWidth
        if flag {
            color.set()
            NSBezierPath(roundedRect: caret, xRadius: Self.caretWidth / 2, yRadius: Self.caretWidth / 2).fill()
        } else {
            setNeedsDisplay(caret, avoidAdditionalLayout: true)
        }
    }

    // Every redraw reaches the right edge of the wider insertion point, so none is left behind.
    override func setNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        var widened = rect
        widened.size.width += Self.caretWidth
        super.setNeedsDisplay(widened, avoidAdditionalLayout: flag)
    }
}
