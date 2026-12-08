// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

final class WelcomeWindowController: NSWindowController, NSWindowDelegate {
    static let shared = WelcomeWindowController()

    let model = WelcomeModel()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: WelcomeView.size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = NSLocalizedString("欢迎使用 Deck", comment: "Welcome: window title")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // An empty toolbar gives the window the corners and the place of its buttons that the settings have.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace]
        super.init(window: window)
        window.delegate = self

        model.onFinish = { [weak self] in
            self?.close()
            MainWindowController.shared.toggleWindow()
        }
        let host = NSHostingView(rootView: WelcomeView(model: model))
        host.sizingOptions = []
        // The title bar lies over the content.
        host.safeAreaRegions = []
        host.autoresizingMask = [.width, .height]
        // As the content view itself it would add the height of the title bar to the window.
        let content = NSView(frame: NSRect(origin: .zero, size: WelcomeView.size))
        host.frame = content.bounds
        content.addSubview(host)
        window.contentView = content
        window.setFrame(NSRect(origin: .zero, size: WelcomeView.size), display: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show() {
        if window?.isVisible == false {
            window?.center()
            model.migration.scan()
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Whether an event is for the guide or a popover of it.
    func ownsEventWindow(_ candidate: NSWindow?) -> Bool {
        guard let candidate, let window else { return false }
        return candidate === window || candidate.parent === window
    }

    func windowWillClose(_ notification: Notification) {
        AccessibilityGuide.shared.stop()
    }
}
