// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

final class ConfettiWindowController {
    static let shared = ConfettiWindowController()

    private var panels: [NSPanel] = []
    private var dismissWorkItem: DispatchWorkItem?

    private init() {}

    @MainActor
    func show(duration: TimeInterval) {
        closePanels()

        let token = UUID()
        for screen in NSScreen.screens {
            let panel = makePanel(for: screen, token: token)
            panels.append(panel)
            panel.orderFront(nil)
        }

        scheduleDismiss(after: duration)
    }

    @MainActor
    func dismiss() {
        closePanels()
    }

    private func scheduleDismiss(after duration: TimeInterval) {
        dismissWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.closePanels()
            }
        }
        dismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: workItem)
    }

    @MainActor
    private func closePanels() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        for panel in panels {
            panel.orderOut(nil)
        }
        panels.removeAll()
    }

    private func makePanel(for screen: NSScreen, token: UUID) -> NSPanel {
        let panel = NSPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
            screen: screen
        )

        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isReleasedWhenClosed = false

        let hostingView = NSHostingView(rootView: ConfettiRibbonView(token: token))
        hostingView.frame = panel.contentView?.bounds ?? .zero
        hostingView.autoresizingMask = [.width, .height]
        panel.contentView = hostingView

        return panel
    }
}
