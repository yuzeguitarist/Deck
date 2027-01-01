// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

final class PreviewWindowController {
    private unowned let owner: any PreviewOwner
    private(set) var window: NSWindow?
    private let contentViewModel = PreviewContentViewModel()
    var item: ClipboardItem? { contentViewModel.item }

    init(owner: any PreviewOwner) {
        self.owner = owner
    }

    /// Makes the content ready, so that showing it does not take long and does not hold up the app.
    func prepare(_ item: ClipboardItem, relativeTo parentWindow: NSWindow) async {
        let frame = owner.previewFrame(for: PreviewWindowHeight.forItem(item).windowSize, beside: parentWindow)
        await PreviewWindowContent.prepare(item, size: Self.visibleSize(of: frame), displayScale: parentWindow.backingScaleFactor)
    }

    func show(item: ClipboardItem, relativeTo parentWindow: NSWindow?) {
        guard let parentWindow else { return }
        let window = window ?? createWindow()
        if contentViewModel.item !== item || !window.isVisible {
            configureWindowSharing()
            syncAppearance(parentWindow.appearance)
            contentViewModel.item = item
        }
        updateFrame(relativeTo: parentWindow)
        if !window.isVisible { attach(to: parentWindow) }
    }

    /// As a child below the panel, the preview keeps the panel's level, so whatever opens from the preview, such as
    /// a context menu, is above the panel too. `orderOut` ends the relation.
    private func attach(to panel: NSWindow) {
        guard let window else { return }
        panel.addChildWindow(window, ordered: .below)
    }

    func hide() {
        window?.orderOut(nil)
        // Drop the previewed item so its text storage, PDF or Quick Look views are freed.
        contentViewModel.item = nil
    }

    /// Tears down the preview window entirely; it is recreated on the next `show`.
    func releaseResources() {
        guard window?.isVisible != true else { return }
        hide()
        window?.contentView = nil
        window?.close()
        window = nil
    }

    func configureWindowSharing() {
        window?.sharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
    }

    func isPointInside(_ point: NSPoint) -> Bool {
        guard let window = window, window.isVisible else { return false }
        return window.frame.contains(point)
    }

    /// The text that is selected in the picture that shows.
    var selectedImageText: String? {
        window.flatMap { $0.isVisible ? ImageTextSelection.selectedText(in: $0) : nil }
    }

    func syncPosition(relativeTo parentWindow: NSWindow?) {
        guard window?.isVisible == true, let parentWindow else { return }
        updateFrame(relativeTo: parentWindow)
    }

    private func createWindow() -> NSWindow {
        let window = ClearGlassPanel(
            contentRect: NSRect(origin: .zero, size: PreviewWindowHeight.standard.windowSize),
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
        let hosting = NSHostingView(rootView: PreviewWindowContentWrapper(viewModel: contentViewModel, owner: owner))
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = .clear
        hosting.layer?.contentsFormat = .RGBA8Uint
        hosting.layer?.drawsAsynchronously = false
        window.contentView = hosting

        self.window = window
        return window
    }

    func syncAppearance(_ appearance: NSAppearance?) {
        guard let window else { return }
        if window.appearance?.name != appearance?.name {
            window.appearance = appearance
        }
    }

    private static func visibleSize(of frame: CGRect) -> CGSize {
        CGSize(width: frame.width - PreviewChromeMetrics.outerPadding, height: frame.height - PreviewChromeMetrics.outerPadding)
    }

    /// Switches sizes with a hard cut everywhere, so one side never keeps a stale scale animation.
    private func updateFrame(relativeTo parentWindow: NSWindow) {
        guard let window, let item = contentViewModel.item else { return }
        let frame = owner.previewFrame(for: PreviewWindowHeight.forItem(item).windowSize, beside: parentWindow)
        let size = Self.visibleSize(of: frame)
        if contentViewModel.size != size { contentViewModel.size = size }
        if window.frame != frame { window.setFrame(frame, display: false) }
    }
}
