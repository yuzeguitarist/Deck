// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

extension Notification.Name {
    static let deckRefreshUpdatePrompt = Notification.Name("DeckRefreshUpdatePrompt")
}

@MainActor
final class UpdatePromptWindowController: NSWindowController {
    static let shared = UpdatePromptWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 620),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.center()
        window.backgroundColor = NSColor(SettingsColors.background)
        window.contentView = NSHostingView(rootView: EmptyView())

        super.init(window: window)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRefreshUpdatePrompt(_:)),
            name: .deckRefreshUpdatePrompt,
            object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc
    private func handleRefreshUpdatePrompt(_ note: Notification) {
        guard let update = note.object as? UpdateInfo else { return }
        show(update: update)
    }

    func show(update: UpdateInfo) {
        load(update)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func load(_ update: UpdateInfo) {
        let view = UpdatePromptView(
            updateService: UpdateService.shared,
            update: update
        ) { [weak self] in
            self?.closeWindow()
        }

        let content = NSHostingView(rootView: view)
        // The view reaches below the title bar, and the window is as high as the view.
        content.safeAreaRegions = []
        window?.contentView = content
    }

    func closeWindow() {
        window?.close()
    }
}
