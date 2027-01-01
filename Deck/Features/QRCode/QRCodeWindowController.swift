// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

final class QRCodeWindowController {
    static let shared = QRCodeWindowController()

    private var window: QRCodeOverlayPanel?
    private var keyMonitor: Any?
    private let viewModel = QRCodeViewModel()

    private init() {}

    func configureWindowSharing() {
        window?.sharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
    }

    func show(url: URL, relativeTo parentWindow: NSWindow?, takesKeyboard: Bool = true) {
        viewModel.update(url: url)
        let targetScreen = parentWindow?.screen ?? NSScreen.main
        if window?.takesKeyboard != takesKeyboard || (targetScreen != nil && window?.screen != targetScreen) {
            window?.orderOut(nil)
            createWindow(on: targetScreen, takesKeyboard: takesKeyboard)
        } else if let screenFrame = targetScreen?.frame {
            window?.setFrame(screenFrame, display: true)
        }

        configureWindowSharing()
        guard takesKeyboard else {
            window?.orderFrontRegardless()
            return
        }
        MainWindowController.shared.setOverlayActive(true)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        startKeyMonitor()
    }

    func hide() {
        window?.orderOut(nil)
        guard window?.takesKeyboard == true else { return }
        stopKeyMonitor()
        MainWindowController.shared.setOverlayActive(false)
        if let panelWindow = MainWindowController.shared.window {
            panelWindow.makeKeyAndOrderFront(nil)
            if DeckViewModel.shared.focusArea == .search {
                DeckViewModel.shared.refreshSearchFocus()
            }
        }
    }

    private func createWindow(on screen: NSScreen?, takesKeyboard: Bool) {
        let frame = screen?.frame ?? NSScreen.main?.frame ?? .zero
        let window = QRCodeOverlayPanel(contentRect: frame, takesKeyboard: takesKeyboard)
        window.level = .screenSaver
        window.sharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovable = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.hidesOnDeactivate = false

        let contentView = QRCodeOverlayContent(viewModel: viewModel) { [weak self] in
            self?.hide()
        }
        let hosting = NSHostingView(rootView: contentView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentView = hosting

        self.window = window
    }

    private func startKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == KeyCode.escape {
                self?.hide()
                return nil
            }
            return event
        }
    }

    private func stopKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
}
