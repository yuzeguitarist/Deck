// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

final class PreviewWindowController {
    private(set) static var isInitialized = false
    static let shared: PreviewWindowController = {
        isInitialized = true
        return PreviewWindowController()
    }()

    static func releaseResourcesIfInitialized() {
        guard isInitialized else { return }
        shared.releaseResources()
    }

    private var window: NSWindow?
    private var hostingView: NSHostingView<PreviewWindowContentWrapper>?
    private var contentViewModel = PreviewContentViewModel()
    private var currentItemId: Int64?
    private var currentHeight: PreviewWindowHeight = .standard
    private var frameAnimationTimer: Timer?
    private var isClipItemDragLevelRelaxed = false

    private init() {}

    func show(item: ClipboardItem, relativeTo parentWindow: NSWindow?) {
        let targetHeight = PreviewWindowHeight.forItem(item)

        if currentItemId == item.id, window?.isVisible == true {
            updatePosition(relativeTo: parentWindow)
            return
        }

        if window == nil {
            createWindow(height: targetHeight)
        }
        configureWindowSharing()

        let needsHeightAnimation = window?.isVisible == true && currentHeight != targetHeight
        let shouldOrderFront = window?.isVisible != true

        currentItemId = item.id

        if needsHeightAnimation {
            // Switch sizes with a hard cut everywhere, so one side never keeps a stale scale animation.
            frameAnimationTimer?.invalidate()
            frameAnimationTimer = nil
            currentHeight = targetHeight
            updateContent(item: item)
            applyTargetFrameImmediately(height: targetHeight, relativeTo: parentWindow)
            if shouldOrderFront {
                window?.orderFront(nil)
            }
        } else {
            frameAnimationTimer?.invalidate()
            frameAnimationTimer = nil
            currentHeight = targetHeight
            updateWindowSize(height: targetHeight)
            updateContent(item: item)
            updatePosition(relativeTo: parentWindow)
            if shouldOrderFront {
                window?.orderFront(nil)
            }
        }
    }

    func hide() {
        frameAnimationTimer?.invalidate()
        frameAnimationTimer = nil
        window?.orderOut(nil)
        currentItemId = nil
        // Drop the previewed item so its text storage, PDF or Quick Look views are freed.
        contentViewModel.item = nil
    }

    /// Tears down the preview window entirely; it is recreated on the next `show`.
    func releaseResources() {
        guard window?.isVisible != true else { return }
        hide()
        ImageTextSelection.releaseResources()
        window?.contentView = nil
        window?.close()
        hostingView = nil
        window = nil
    }

    func configureWindowSharing() {
        window?.sharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
    }

    func applyWindowLevelPreference() {
        guard let window else { return }
        window.level = resolvedWindowLevel()
    }

    private func resolvedWindowLevel() -> NSWindow.Level {
        #if DEBUG
        if MainWindowController.isStaged || MemOptIsolation.isActive { return NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1) }
        #endif
        guard DeckUserDefaults.keepPanelAboveOtherApps else { return DeckViewModel.shared.isPanelPinned ? .floating : .normal }
        return isClipItemDragLevelRelaxed ? .statusBar : .popUpMenu
    }

    func beginClipItemDragWindowLevelRelaxation() {
        guard DeckUserDefaults.keepPanelAboveOtherApps else { return }
        guard !isClipItemDragLevelRelaxed else { return }
        isClipItemDragLevelRelaxed = true
        applyWindowLevelPreference()
    }

    func endClipItemDragWindowLevelRelaxation() {
        guard isClipItemDragLevelRelaxed else { return }
        isClipItemDragLevelRelaxed = false
        applyWindowLevelPreference()
    }

    func isPointInside(_ point: NSPoint) -> Bool {
        guard let window = window, window.isVisible else { return false }
        return window.frame.contains(point)
    }

    func syncPosition(relativeTo parentWindow: NSWindow?) {
        guard window?.isVisible == true else { return }
        updatePosition(relativeTo: parentWindow)
    }

    func updateContent(item: ClipboardItem) {
        contentViewModel.item = item
        contentViewModel.heightMode = PreviewWindowHeight.forItem(item)
    }

    private func createWindow(height: PreviewWindowHeight) {
        let window = ClearGlassPanel(
            contentRect: NSRect(x: 0, y: 0, width: height.windowWidth, height: height.windowHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovable = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        // Create the hosting view once; later updates only touch the view model.
        let contentWrapper = PreviewWindowContentWrapper(viewModel: contentViewModel)
        let hosting = NSHostingView(rootView: contentWrapper)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = .clear
        hosting.layer?.contentsFormat = .RGBA8Uint
        hosting.layer?.drawsAsynchronously = false
        window.contentView = hosting

        self.hostingView = hosting
        self.window = window
        window.appearance = MainWindowController.existing?.window?.appearance
        applyWindowLevelPreference()
        configureWindowSharing()
        self.currentHeight = height
    }

    func syncAppearance(_ appearance: NSAppearance?) {
        guard let window else { return }
        if window.appearance?.name != appearance?.name {
            window.appearance = appearance
        }
    }

    private func updateWindowSize(height: PreviewWindowHeight) {
        guard let window = window else { return }
        let currentSize = window.frame.size
        if abs(currentSize.height - height.windowHeight) < 0.5,
           abs(currentSize.width - height.windowWidth) < 0.5 {
            return
        }
        var frame = window.frame
        frame.size.width = height.windowWidth
        frame.size.height = height.windowHeight
        window.setFrame(frame, display: false)
    }

    private func applyTargetFrameImmediately(height: PreviewWindowHeight, relativeTo parentWindow: NSWindow?) {
        guard let window = window else { return }
        if let parentWindow {
            let frame = targetFrame(for: height, relativeTo: parentWindow)
            window.setFrame(frame, display: false)
        } else {
            updateWindowSize(height: height)
            updatePosition(relativeTo: parentWindow)
        }
    }

    private func updatePosition(relativeTo parentWindow: NSWindow?) {
        guard let window = window, let parent = parentWindow else { return }

        let target = targetFrame(for: currentHeight, relativeTo: parent)
        let current = window.frame
        if abs(current.origin.x - target.origin.x) < 0.5,
           abs(current.origin.y - target.origin.y) < 0.5 {
            return
        }
        var frame = current
        frame.origin = target.origin
        window.setFrame(frame, display: false)
    }

    private func targetFrame(for height: PreviewWindowHeight, relativeTo parent: NSWindow) -> NSRect {
        let parentFrame = parent.frame
        let width = height.windowWidth
        let windowHeight = height.windowHeight

        let x: CGFloat
        let y: CGFloat
        if DeckViewModel.shared.layoutMode == .vertical {
            if DeckViewModel.shared.verticalPanelSide == .left {
                x = parentFrame.maxX + 10
            } else {
                x = parentFrame.minX - width - 10
            }
            y = parentFrame.maxY - windowHeight
        } else {
            x = parentFrame.midX - width / 2
            y = parentFrame.maxY - 10
        }
        return NSRect(x: x, y: y, width: width, height: windowHeight)
    }

}
