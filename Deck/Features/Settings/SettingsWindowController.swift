// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Darwin
import SwiftUI

final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()
    /// Hook wired by the App layer to initialize lazily-deferred services when enabled in Settings.
    static var onPreferencesChangedWhileOpen: (() -> Void)?
    private var savedFrame: NSRect?
    private var isObservingTextEditing = false
    private var windowCloseObserver: NSObjectProtocol?
    private var settingsDefaultsObserver: NSObjectProtocol?

    private init() {
        let window = Self.makeSettingsWindow()
        super.init(window: window)
        configureWindowLifecycle(for: window)
        installContent(in: window)
        window.center()
    }

    private static func makeSettingsWindow() -> SettingsWindow {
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

        window.title = NSLocalizedString("Deck 设置", comment: "Settings window title")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 700, height: 460)
        window.maxSize = NSSize(width: 1280, height: 1000)
        window.collectionBehavior = [.moveToActiveSpace]
        return window
    }

    private func configureWindowLifecycle(for window: NSWindow) {
        installTextEditingAppearanceObserver()
        installSettingsDefaultsObserver()
        if let windowCloseObserver {
            NotificationCenter.default.removeObserver(windowCloseObserver)
        }
        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleWindowWillClose()
            }
        }
    }

    private func ensureWindow() -> NSWindow {
        if let existing = super.window {
            return existing
        }
        let recreated = Self.makeSettingsWindow()
        super.window = recreated
        configureWindowLifecycle(for: recreated)
        if let savedFrame {
            recreated.setFrame(savedFrame, display: false)
        } else {
            recreated.center()
        }
        return recreated
    }

    // MARK: - Content lifetime

    /// The settings UI holds timers (permission polling, LAN status, interface scans)
    /// and a large view tree. Release it right after close animation finishes so SwiftUI
    /// graphs and Core Animation backing stores return promptly to the OS.
    private static let contentReleaseDelay: TimeInterval = 0.25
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

    private func ensureContent(in window: NSWindow) {
        contentReleaseWork?.cancel()
        contentReleaseWork = nil
        installTextEditingAppearanceObserver()
        installSettingsDefaultsObserver()
        guard !hasContent else { return }
        let frame = window.frame
        installContent(in: window)
        window.setFrame(frame, display: false)
    }

    private func handleWindowWillClose() {
        // Trigger immediate one-shot CAContext/IOSurface release on close.
        window?.orderOut(nil)
        contentReleaseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let window = self.window, !window.isVisible else { return }
            self.savedFrame = window.frame
            window.toolbar = nil
            window.delegate = nil
            window.contentViewController = nil
            window.contentView = nil
            self.hasContent = false
            self.removeTextEditingAppearanceObserver()
            self.removeSettingsDefaultsObserver()
            if let windowCloseObserver = self.windowCloseObserver {
                NotificationCenter.default.removeObserver(windowCloseObserver)
                self.windowCloseObserver = nil
            }
            window.minSize = NSSize(width: 1, height: 1)
            window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: 1, height: 1)), display: false)
            window.orderOut(nil)
            self.window = nil
            malloc_zone_pressure_relief(nil, 0)
        }
        contentReleaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.contentReleaseDelay, execute: work)
    }

    /// Sheets and popovers presented by the settings window are separate windows, so a notification keeps cursor color and focus ring consistent.
    private func installTextEditingAppearanceObserver() {
        guard !isObservingTextEditing else { return }
        isObservingTextEditing = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(textSelectionDidChange(_:)),
            name: NSTextView.didChangeSelectionNotification,
            object: nil
        )
    }

    private func removeTextEditingAppearanceObserver() {
        guard isObservingTextEditing else { return }
        isObservingTextEditing = false
        NotificationCenter.default.removeObserver(
            self,
            name: NSTextView.didChangeSelectionNotification,
            object: nil
        )
    }

    private func installSettingsDefaultsObserver() {
        guard settingsDefaultsObserver == nil else { return }
        settingsDefaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: DeckUserDefaults.storage,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                SettingsWindowController.onPreferencesChangedWhileOpen?()
            }
        }
    }

    private func removeSettingsDefaultsObserver() {
        if let settingsDefaultsObserver {
            NotificationCenter.default.removeObserver(settingsDefaultsObserver)
            self.settingsDefaultsObserver = nil
        }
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
        if let existing = window, existing.isVisible {
            existing.close()
        } else {
            let window = ensureWindow()
            ensureContent(in: window)
            if savedFrame == nil {
                window.center()
            }
            window.makeKeyAndOrderFront(nil)
            _ = NSRunningApplication.current.activate(options: [.activateAllWindows])
        }
    }

    func showWindow() {
        let window = ensureWindow()
        ensureContent(in: window)
        if !window.isVisible, savedFrame == nil {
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
final class SettingsFieldEditor: NSTextView {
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
