// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Darwin
import SwiftUI

@MainActor
final class PasteQueueHUDController: NSObject {
    static let shared = PasteQueueHUDController()

    private static let windowReleaseDelay: TimeInterval = 5.0
    private(set) var window: NSWindow?
    private var hostingView: NSHostingView<PasteQueueHUDView>?
    private var viewModel = PasteQueueHUDViewModel()
    private var trackingArea: NSTrackingArea?
    private var windowReleaseWork: DispatchWorkItem?
    private var isMouseOverHUD = false

    private override init() {
        super.init()
    }

    func show() {
        windowReleaseWork?.cancel()
        windowReleaseWork = nil
        updateViewModel()

        guard viewModel.remainingCount > 0 else {
            hide()
            return
        }

        if window == nil {
            createWindow()
        }

        // While the queue goes on, the capsule stays where it is.
        if window?.isVisible != true {
            updatePosition()
        }
        configureWindowSharing()
        window?.orderFront(nil)
        startCursorTracking()
    }

    func hide() {
        window?.orderOut(nil)
        stopCursorTracking()
        viewModel.nextItem = nil

        windowReleaseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let window = self.window, !window.isVisible else { return }
            self.stopCursorTracking()
            window.contentView = nil
            window.close()
            self.hostingView = nil
            self.window = nil
            malloc_zone_pressure_relief(nil, 0)
        }
        windowReleaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.windowReleaseDelay, execute: work)
    }

    /// Update HUD content (call after pasteNext)
    func update() {
        updateViewModel()

        if viewModel.remainingCount <= 0 {
            hide()
            return
        }

        if window?.isVisible != true {
            show()
        }
    }

    private func updateViewModel() {
        let service = PasteQueueService.shared

        // Get the next item to paste (without advancing the index)
        let nextItem: ClipboardItem?
        if !service.queue.isEmpty && service.remainingCount > 0 {
            let currentIndex = service.queue.count - service.remainingCount
            nextItem = service.queue[safe: currentIndex]
        } else {
            nextItem = nil
        }

        viewModel.nextItem = nextItem
        viewModel.remainingCount = service.remainingCount
        viewModel.totalCount = service.queue.count
    }

    func configureWindowSharing() {
        window?.sharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
    }

    func createWindow() {
        let window = DraggableHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 70),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        window.level = .popUpMenu
        window.sharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovable = true
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.ignoresMouseEvents = false
        window.acceptsMouseMovedEvents = true

        let hudView = PasteQueueHUDView(viewModel: viewModel)
        let hosting = NSHostingView(rootView: hudView)

        window.contentView = hosting
        // The window would take the height of the capsule only after it was placed, and move away.
        window.setContentSize(NSSize(width: window.frame.width, height: hosting.fittingSize.height))
        window.onDragEnd = { DeckUserDefaults.pasteQueueHUDPosition = $0 }

        self.hostingView = hosting
        self.window = window
    }

    private func updatePosition() {
        guard let window = window, let screen = NSScreen.main else { return }

        // Default: bottom-right corner of the screen.
        let padding: CGFloat = 20
        let corner = NSPoint(
            x: screen.visibleFrame.maxX - window.frame.width - padding,
            y: screen.visibleFrame.minY + padding
        )
        window.setFrameOrigin(PasteQueueHUDPlacement.origin(
            closestTo: DeckUserDefaults.pasteQueueHUDPosition ?? corner,
            size: window.frame.size,
            on: NSScreen.screens.map(\.visibleFrame)
        ))
    }

    // MARK: - Cursor Tracking

    /// Uses a window-local NSTrackingArea instead of global `.mouseMoved` event monitors,
    /// avoiding OS-wide cursor movement wakeups while the HUD is shown.
    private func startCursorTracking() {
        stopCursorTracking()
        guard let contentView = window?.contentView else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        contentView.addTrackingArea(area)
        trackingArea = area
    }

    private func stopCursorTracking() {
        if let trackingArea, let contentView = window?.contentView {
            contentView.removeTrackingArea(trackingArea)
        }
        trackingArea = nil
        if isMouseOverHUD {
            isMouseOverHUD = false
            NSCursor.arrow.set()
        }
    }

    @objc(mouseEntered:)
    func mouseEntered(_ event: NSEvent) {
        guard window?.isVisible == true, !isMouseOverHUD else { return }
        isMouseOverHUD = true
        NSCursor.openHand.set()
    }

    @objc(mouseExited:)
    func mouseExited(_ event: NSEvent) {
        guard isMouseOverHUD else { return }
        isMouseOverHUD = false
        NSCursor.arrow.set()
    }
}

/// NSPanel subclass that never becomes key, to avoid a focus ring. It follows the pointer itself: the system
/// does not move a window by what SwiftUI draws in it, and the capsule is drawn all over.
private final class DraggableHUDPanel: ClearGlassPanel {
    var onDragEnd: ((NSPoint) -> Void)?
    /// Where the pointer holds the window.
    private var grip: NSPoint?
    private var isDragging = false

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        super.sendEvent(event)
        switch event.type {
        case .leftMouseDown:
            grip = event.locationInWindow
            isDragging = false
        case .leftMouseDragged:
            // The location in the window may be from before the last move. That on the screen, from its top, is not.
            guard let grip, let pointer = event.cgEvent?.location, let top = NSScreen.screens.first?.frame.maxY else { return }
            isDragging = true
            setFrameOrigin(PasteQueueHUDPlacement.origin(
                closestTo: NSPoint(x: pointer.x - grip.x, y: top - pointer.y - grip.y),
                size: frame.size,
                on: NSScreen.screens.map(\.visibleFrame)
            ))
        case .leftMouseUp:
            if isDragging { onDragEnd?(frame.origin) }
            grip = nil
            isDragging = false
        default:
            break
        }
    }
}
