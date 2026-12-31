// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Rule picker popup: uses a standalone NSPanel so it is not clipped by the panel

import AppKit
import SwiftUI

private final class SearchRulePickerPanel: ClearGlassPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class SearchRulePickerPanelController {
    private(set) static var isInitialized = false
    static let shared: SearchRulePickerPanelController = {
        isInitialized = true
        return SearchRulePickerPanelController()
    }()

    static func hideIfInitialized() {
        guard isInitialized else { return }
        shared.hide()
    }

    static func releaseResourcesIfInitialized() {
        guard isInitialized else { return }
        shared.hide()
    }

    private var panel: SearchRulePickerPanel?
    private var hostingView: NSHostingView<SearchRulePickerView>?
    private weak var anchorView: NSView?
    private var windowObservers: [NSObjectProtocol] = []
    private var lastWidth: CGFloat = 0
    private var scheduledWork: DispatchWorkItem?

    private let spacing: CGFloat = 4

    private init() {}

    func show(relativeTo anchor: NSView, width: CGFloat) {
        anchorView = anchor
        schedule(show: true, width: width, window: anchor.window)
    }

    func update(relativeTo anchor: NSView? = nil, width: CGFloat) {
        if let anchor {
            anchorView = anchor
        }
        guard panel != nil else { return }
        schedule(show: false, width: width, window: anchorView?.window)
    }

    func hide() {
        scheduledWork?.cancel()
        scheduledWork = nil
        removeWindowObservers()
        hostingView = nil
        guard let panel else { return }
        self.panel = nil
        // As long as the panel below takes to leave, so both go together.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : Const.hideDuration
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                panel.parent?.removeChildWindow(panel)
                panel.contentView = nil
                panel.close()
            }
        }
    }

    private func ensurePanel() {
        guard panel == nil else { return }
        let p = SearchRulePickerPanel(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: true
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.transient, .fullScreenAuxiliary, .canJoinAllSpaces]
        panel = p
    }

    private func updateContent(width: CGFloat) {
        lastWidth = width
        let root = SearchRulePickerView(width: width)
        if let hostingView {
            hostingView.rootView = root
        } else {
            let hv = NSHostingView(rootView: root)
            hv.wantsLayer = true
            hv.layer?.contentsFormat = .RGBA8Uint
            hv.layer?.drawsAsynchronously = false
            hostingView = hv
            panel?.contentView = hv
        }

        guard let hostingView else { return }
        let targetWidth = width
        hostingView.setFrameSize(NSSize(width: targetWidth, height: 10))
        hostingView.layoutSubtreeIfNeeded()
        var size = hostingView.fittingSize
        size.width = targetWidth
        hostingView.setFrameSize(size)
        panel?.setContentSize(size)
    }

    private func updatePosition(width: CGFloat) {
        guard let anchorView, let window = anchorView.window, let panel else { return }
        if panel.appearance?.name != window.appearance?.name {
            panel.appearance = window.appearance
        }
        let anchorRect = anchorView.convert(anchorView.bounds, to: nil)
        let screenRect = window.convertToScreen(anchorRect)
        let contentSize = panel.contentView?.frame.size ?? NSSize(width: max(width, lastWidth), height: 1)
        let origin: NSPoint

        if DeckViewModel.shared.layoutMode == .vertical {
            // Portrait mode: placed outside the main panel to avoid covering the search input and history list.
            let x: CGFloat
            if DeckViewModel.shared.verticalPanelSide == .left {
                x = window.frame.maxX + 20
            } else {
                // When docked right, the leftward popup's visual gap looks tighter; add a little extra spacing to keep it consistent.
                x = window.frame.minX - contentSize.width - 35
            }
            origin = NSPoint(
                x: x,
                y: window.frame.maxY - contentSize.height - Const.panelTopPadding
            )
        } else {
            let windowTop = window.frame.maxY
            origin = NSPoint(x: screenRect.minX, y: windowTop + spacing)
        }

        let safeOrigin = clampedOrigin(origin, size: contentSize, on: window.screen ?? NSScreen.main)
        panel.setFrame(NSRect(origin: safeOrigin, size: contentSize), display: true)
    }

    private func clampedOrigin(_ origin: NSPoint, size: NSSize, on screen: NSScreen?) -> NSPoint {
        guard let visibleFrame = screen?.visibleFrame else { return origin }

        let inset: CGFloat = 4
        let minX = visibleFrame.minX + inset
        let maxX = max(minX, visibleFrame.maxX - size.width - inset)
        let minY = visibleFrame.minY + inset
        let maxY = max(minY, visibleFrame.maxY - size.height - inset)

        return NSPoint(
            x: min(max(origin.x, minX), maxX),
            y: min(max(origin.y, minY), maxY)
        )
    }

    private func attachToWindowIfNeeded(_ window: NSWindow?) {
        guard let window, let panel else { return }
        if panel.parent != window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        observeWindow(window)
    }

    private func observeWindow(_ window: NSWindow) {
        removeWindowObservers()
        let center = NotificationCenter.default
        let moveObserver = center.addObserver(
            forName: NSWindow.didMoveNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.updatePosition(width: self.lastWidth)
            }
        }
        let resizeObserver = center.addObserver(
            forName: NSWindow.didResizeNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.updatePosition(width: self.lastWidth)
            }
        }
        windowObservers = [moveObserver, resizeObserver]
    }

    private func removeWindowObservers() {
        let center = NotificationCenter.default
        for token in windowObservers {
            center.removeObserver(token)
        }
        windowObservers.removeAll()
    }

    private func schedule(show: Bool, width: CGFloat, window: NSWindow?) {
        scheduledWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.ensurePanel()
            let targetWindow = window ?? self.anchorView?.window
            self.updateContent(width: width)
            self.updatePosition(width: width)
            self.attachToWindowIfNeeded(targetWindow)
            if show {
                self.panel?.orderFront(nil)
            }
        }
        scheduledWork = work
        DispatchQueue.main.async(execute: work)
    }
}
