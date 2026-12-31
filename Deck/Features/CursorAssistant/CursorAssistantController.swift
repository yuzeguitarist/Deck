// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Darwin
import SwiftUI

/// The window of the cursor assistant. The service decides when it is there and what is selected.
@MainActor
final class CursorAssistantController {
    static let shared = CursorAssistantController()

    private let viewModel = CursorAssistantViewModel()
    private(set) var window: NSWindow?
    private var clickMonitors: [Any] = []
    /// Above everything, except in a check.
    var level = NSWindow.Level.popUpMenu

    private init() {
        let service = CursorAssistantService.shared
        service.onShow = { [weak self] items, caret in self?.show(items, at: caret) }
        service.onHide = { [weak self] in self?.hide() }
        service.onSelect = { [weak self] item, focus in self?.paste(item, at: focus) }
        service.onSelectionChange = { [weak self] index in self?.viewModel.selectedIndex = index }
    }

    /// Shows the items beside the insertion point, a frame on the screen.
    func show(_ items: [ClipboardItem], at caret: CGRect) {
        viewModel.items = items
        viewModel.selectedIndex = 0
        viewModel.pointer = NSEvent.mouseLocation

        let window = window ?? makeWindow()
        self.window = window
        configureWindowSharing()
        let size = CursorAssistantView.size(for: items.count)
        let origin = CaretGeometry.listOrigin(
            size: size, textInset: CursorAssistantView.textInset, caret: caret, screens: NSScreen.screens.map(\.visibleFrame)
        )
        window.setFrame(NSRect(origin: origin, size: size), display: true)
        window.orderFrontRegardless()
        // The shadow keeps the outline of a list with another height.
        window.invalidateShadow()
        watchClicks()
    }

    private func hide() {
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors = []
        viewModel.items = []
        viewModel.selectedIndex = 0
        if let window {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
            self.window = nil
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    private func paste(_ item: ClipboardItem, at focus: CursorAssistantFocus) {
        let clipboard = ClipboardService.shared
        guard let app = NSRunningApplication(processIdentifier: focus.application),
              clipboard.paste(item, asPlainText: false, deferBookkeeping: true),
              let revision = clipboard.lastPastedChangeCount else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard CursorAssistantService.shared.editor.focus == focus,
                  clipboard.pasteboard.changeCount == revision,
                  clipboard.simulatePaste(item: item, targetApplication: app) else { return }
            clipboard.commitQueuedPasteBookkeeping(
                for: item, pastedAsRecognizedText: false, recordInHistory: true, expectedChangeCount: revision
            )
        }
    }

    func configureWindowSharing() {
        window?.sharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
    }

    private func makeWindow() -> NSWindow {
        let window = ClearGlassPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = level
        window.sharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovable = false
        window.hidesOnDeactivate = false
        window.animationBehavior = .none
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let host = NSHostingView(rootView: CursorAssistantView(viewModel: viewModel) { CursorAssistantService.shared.select($0) })
        host.sizingOptions = []
        window.contentView = host
        return window
    }

    /// A click beside the list puts it away.
    private func watchClicks() {
        guard clickMonitors.isEmpty else { return }
        let hideIfOutside: @Sendable () -> Void = {
            Task { @MainActor in
                guard let window = CursorAssistantController.shared.window, !window.frame.contains(NSEvent.mouseLocation) else { return }
                CursorAssistantService.shared.hide()
            }
        }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        clickMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: clicks) { _ in hideIfOutside() },
            NSEvent.addLocalMonitorForEvents(matching: clicks) { event in
                hideIfOutside()
                return event
            }
        ].compactMap { $0 }
    }
}
