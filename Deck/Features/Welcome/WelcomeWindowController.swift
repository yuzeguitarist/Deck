// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

final class WelcomeWindowController: NSWindowController {
    static let shared = WelcomeWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1026, height: 500),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )

        window.title = NSLocalizedString("欢迎使用 Deck", comment: "Welcome: window title")
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = true
        window.center()
        window.isReleasedWhenClosed = false

        let welcomeView = WelcomeView {
            WelcomeWindowController.shared.closeWindow()
            // Open settings after welcome
            SettingsWindowController.shared.showWindow()
        }

        window.contentView = NSHostingView(rootView: welcomeView)

        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show() {
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func closeWindow() {
        window?.close()
    }
}

#Preview {
    WelcomeView(onComplete: {})
}
