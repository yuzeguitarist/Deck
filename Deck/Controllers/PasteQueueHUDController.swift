// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

@MainActor
final class PasteQueueHUDController {
    static let shared = PasteQueueHUDController()

    private var window: NSWindow?
    private var hostingView: NSHostingView<PasteQueueHUDView>?
    private var viewModel = PasteQueueHUDViewModel()
    private var windowDragMonitor: Any?
    private var localCursorMonitor: Any?
    private var globalCursorMonitor: Any?
    private var isMouseOverHUD = false

    private init() {}

    func show() {
        updateViewModel()

        guard viewModel.remainingCount > 0 else {
            hide()
            return
        }

        if window == nil {
            createWindow()
        }

        updatePosition()
        window?.orderFront(nil)
        startCursorTracking()
    }

    func hide() {
        window?.orderOut(nil)
        stopCursorTracking()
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

    private func createWindow() {
        let window = DraggableHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 70),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        window.level = .popUpMenu
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false  // Disable the window shadow; SwiftUI draws its own.
        window.isMovableByWindowBackground = true
        window.isMovable = true
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.ignoresMouseEvents = false
        window.acceptsMouseMovedEvents = true

        let hudView = PasteQueueHUDView(viewModel: viewModel)
        let hosting = NSHostingView(rootView: hudView)

        window.contentView = hosting

        self.hostingView = hosting
        self.window = window
    }

    private func updatePosition() {
        guard let window = window, let screen = NSScreen.main else { return }

        let screenFrame = screen.visibleFrame

        let savedX = DeckUserDefaults.pasteQueueHUDPositionX
        let savedY = DeckUserDefaults.pasteQueueHUDPositionY

        if savedX >= 0 && savedY >= 0 {
            // Ensure the saved position is still on a visible screen.
            let windowSize = window.frame.size
            let x = min(max(savedX, screenFrame.minX), screenFrame.maxX - windowSize.width)
            let y = min(max(savedY, screenFrame.minY), screenFrame.maxY - windowSize.height)
            window.setFrameOrigin(NSPoint(x: x, y: y))
        } else {
            // Default: bottom-right corner of the screen.
            let windowSize = window.frame.size
            let padding: CGFloat = 20
            let x = screenFrame.maxX - windowSize.width - padding
            let y = screenFrame.minY + padding
            window.setFrameOrigin(NSPoint(x: x, y: y))
        }

        startTrackingPosition()
    }

    private func startTrackingPosition() {
        if let monitor = windowDragMonitor {
            NotificationCenter.default.removeObserver(monitor)
            windowDragMonitor = nil
        }

        guard let window = window else { return }

        windowDragMonitor = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.savePosition()
            }
        }
    }

    private func savePosition() {
        guard let window = window else { return }
        let origin = window.frame.origin
        DeckUserDefaults.pasteQueueHUDPositionX = origin.x
        DeckUserDefaults.pasteQueueHUDPositionY = origin.y
    }

    // MARK: - Cursor Tracking

    /// Cursor switching via global/local mouse monitors (does not depend on window key state).
    private func startCursorTracking() {
        stopCursorTracking()

        localCursorMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .mouseEntered, .mouseExited]) { [weak self] event in
            self?.updateCursorIfNeeded()
            return event
        }
        globalCursorMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            self?.updateCursorIfNeeded()
        }
    }

    private func stopCursorTracking() {
        if let monitor = localCursorMonitor {
            NSEvent.removeMonitor(monitor)
            localCursorMonitor = nil
        }
        if let monitor = globalCursorMonitor {
            NSEvent.removeMonitor(monitor)
            globalCursorMonitor = nil
        }
        if isMouseOverHUD {
            isMouseOverHUD = false
            NSCursor.arrow.set()
        }
    }

    private func updateCursorIfNeeded() {
        guard let window = window, window.isVisible else {
            if isMouseOverHUD {
                isMouseOverHUD = false
                NSCursor.arrow.set()
            }
            return
        }

        let mouseLocation = NSEvent.mouseLocation
        let isOver = window.frame.contains(mouseLocation)

        if isOver && !isMouseOverHUD {
            isMouseOverHUD = true
            NSCursor.openHand.set()
        } else if !isOver && isMouseOverHUD {
            isMouseOverHUD = false
            NSCursor.arrow.set()
        }
    }
}

@Observable
final class PasteQueueHUDViewModel {
    var nextItem: ClipboardItem?
    var remainingCount: Int = 0
    var totalCount: Int = 0
}

// MARK: - HUD View

struct PasteQueueHUDView: View {
    @Bindable var viewModel: PasteQueueHUDViewModel

    var body: some View {
        HStack(spacing: Const.space12) {
            Image(systemName: "list.bullet.clipboard")
                .font(.system(size: 16, weight: .medium))

            VStack(alignment: .leading, spacing: 2) {
                if let item = viewModel.nextItem {
                    Text(itemPreviewText(item))
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                } else {
                    Text(NSLocalizedString("队列已空", comment: "Queue empty"))
                        .font(.system(size: 12, weight: .medium))
                        .opacity(0.7)
                }

                Text(
                    String.localizedStringWithFormat(
                        NSLocalizedString("剩余 %lld / %lld", comment: "Remaining queue items"),
                        Int64(viewModel.remainingCount),
                        Int64(viewModel.totalCount)
                    )
                )
                    .font(.system(size: 10))
                    .opacity(0.7)
            }

            Spacer(minLength: 0)

            Text("⇧⌘V")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .opacity(0.6)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.gray.opacity(0.2), in: RoundedRectangle(cornerRadius: 4))
        }
        .padding(.horizontal, Const.space16)
        .padding(.vertical, Const.space12)
        .background { HUDVisualEffectBackground() }
        .clipShape(Capsule())
        .frame(maxWidth: 280)
    }

    private func itemPreviewText(_ item: ClipboardItem) -> String {
        switch item.itemType {
        case .image:
            return "[IMG] \(NSLocalizedString("图片", comment: "Image"))"
        case .file:
            if let paths = item.filePaths, let first = paths.first {
                let name = URL(fileURLWithPath: first).lastPathComponent
                return "[FILE] \(name)"
            }
            return "[FILE] \(NSLocalizedString("文件", comment: "File"))"
        case .color:
            return "[COLOR] \(item.searchText.prefix(20))"
        case .url:
            return "[URL] \(item.searchText.prefix(30))"
        default:
            let text = item.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let preview = String(text.prefix(35))
            return preview.count < text.count ? "\(preview)..." : preview
        }
    }
}

private struct HUDVisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerRadius = 22
        view.layer?.masksToBounds = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// NSPanel subclass that never becomes key, to avoid a focus ring.
private final class DraggableHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
