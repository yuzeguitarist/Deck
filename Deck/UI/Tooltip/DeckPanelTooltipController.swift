// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

final class DeckPanelTooltipPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class DeckPanelTooltipHostingView<Root: View>: NSHostingView<Root> {
    override var isOpaque: Bool { false }
}

final class DeckPanelTooltipController {
    private(set) static var isInitialized = false
    static let shared: DeckPanelTooltipController = {
        isInitialized = true
        return DeckPanelTooltipController()
    }()

    private var panel: DeckPanelTooltipPanel?
    private var hostingView: DeckPanelTooltipHostingView<DeckPanelTooltipBubbleView>?
    private weak var parentWindow: NSWindow?
    private var currentOwnerID: UUID?

    private init() {}

    static func hideIfInitialized(ownerID: UUID) {
        guard isInitialized else { return }
        shared.hide(ownerID: ownerID)
    }

    static func releaseResourcesIfInitialized() {
        guard isInitialized else { return }
        shared.releaseResources()
    }

    static func configureWindowSharingIfInitialized(_ sharingType: NSWindow.SharingType) {
        guard isInitialized else { return }
        if let panel = shared.panel {
            panel.sharingType = sharingType
            // macOS WindowServer permanently latches a window once set to `.none`; recreate lazily if re-enabled.
            if sharingType != .none && panel.sharingType == .none && !panel.isVisible {
                shared.releaseResources()
            }
        }
    }

    #if DEBUG
    var debugPanelSharingType: NSWindow.SharingType? { panel?.sharingType }
    var debugFrame: NSRect? { panel?.frame }
    var debugCurrentBubbleText: String? { hostingView?.rootView.text }
    #endif

    private func ensurePanel() -> (DeckPanelTooltipPanel, DeckPanelTooltipHostingView<DeckPanelTooltipBubbleView>) {
        if let panel, let hostingView {
            return (panel, hostingView)
        }
        let panel = DeckPanelTooltipPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .stationary]

        let hostingView = DeckPanelTooltipHostingView(rootView: DeckPanelTooltipBubbleView(text: ""))
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.layer?.masksToBounds = false
        hostingView.layer?.contentsFormat = .RGBA8Uint
        hostingView.layer?.drawsAsynchronously = false
        panel.contentView = hostingView
        panel.contentView?.superview?.wantsLayer = true
        panel.contentView?.superview?.layer?.backgroundColor = NSColor.clear.cgColor

        self.panel = panel
        self.hostingView = hostingView
        return (panel, hostingView)
    }

    func show(text: String, placement: DeckPanelTooltipPlacement, ownerID: UUID, relativeTo anchorView: NSView) {
        guard let anchorWindow = anchorView.window, anchorWindow.isVisible, !text.isEmpty else { return }

        let (panel, hostingView) = ensurePanel()
        if panel.appearance?.name != anchorWindow.appearance?.name {
            panel.appearance = anchorWindow.appearance
        }
        let isPeekTooltip = placement == .leading
        hostingView.rootView = DeckPanelTooltipBubbleView(
            text: text,
            alignment: isPeekTooltip ? .leading : .center,
            maxLines: isPeekTooltip ? 6 : 4
        )
        hostingView.layoutSubtreeIfNeeded()
        let size = hostingView.fittingSize
        hostingView.setFrameSize(size)

        if parentWindow !== anchorWindow {
            parentWindow?.removeChildWindow(panel)
            anchorWindow.addChildWindow(panel, ordered: .above)
            parentWindow = anchorWindow
        }

        panel.sharingType = anchorWindow.sharingType
        panel.level = NSWindow.Level(rawValue: anchorWindow.level.rawValue + 1)
        panel.collectionBehavior = anchorWindow.collectionBehavior
        panel.setFrame(
            tooltipFrame(for: size, placement: placement, relativeTo: anchorView, in: anchorWindow),
            display: true
        )
        currentOwnerID = ownerID
        panel.orderFront(nil)
    }

    func hide(ownerID: UUID) {
        guard currentOwnerID == ownerID else { return }
        hide()
    }

    func releaseResources() {
        // Keep the tooltip panel alive if another visible window (e.g. Paste Queue HUD) is currently showing it.
        if let parentWindow, parentWindow.isVisible, panel?.isVisible == true {
            return
        }
        currentOwnerID = nil
        hostingView?.rootView = DeckPanelTooltipBubbleView(text: "")
        if let panel {
            panel.orderOut(nil)
            parentWindow?.removeChildWindow(panel)
            panel.contentView = nil
            panel.close()
        }
        parentWindow = nil
        hostingView = nil
        panel = nil
    }

    private func hide() {
        currentOwnerID = nil
        hostingView?.rootView = DeckPanelTooltipBubbleView(text: "")
        if let panel {
            panel.orderOut(nil)
            parentWindow?.removeChildWindow(panel)
        }
        parentWindow = nil
    }

    private func tooltipFrame(
        for size: NSSize,
        placement: DeckPanelTooltipPlacement,
        relativeTo anchorView: NSView,
        in anchorWindow: NSWindow
    ) -> NSRect {
        let anchorRectInWindow = anchorView.convert(anchorView.bounds, to: nil)
        let anchorRectOnScreen = anchorWindow.convertToScreen(anchorRectInWindow)
        let screen = anchorWindow.screen
            ?? NSScreen.screens.first(where: { $0.frame.intersects(anchorRectOnScreen) })
            ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? anchorRectOnScreen.insetBy(dx: -400, dy: -400)
        let gap: CGFloat = 6
        let margin: CGFloat = 8

        var origin: NSPoint
        switch placement {
        case .leading:
            let leftX = anchorWindow.frame.minX - size.width - gap
            let rightX = anchorWindow.frame.maxX + gap
            let preferredX = (leftX >= visibleFrame.minX + margin) ? leftX : rightX
            origin = NSPoint(
                x: preferredX,
                y: anchorRectOnScreen.midY - size.height / 2
            )
        case .top:
            origin = NSPoint(
                x: anchorRectOnScreen.midX - size.width / 2,
                y: anchorRectOnScreen.maxY + 4
            )
            let canShowAbove = anchorRectOnScreen.maxY + 4 + size.height <= visibleFrame.maxY - margin
            let canShowBelow = anchorRectOnScreen.minY - 4 - size.height >= visibleFrame.minY + margin
            if !canShowAbove && canShowBelow {
                origin.y = anchorRectOnScreen.minY - size.height - 4
            }
        case .bottom:
            origin = NSPoint(
                x: anchorRectOnScreen.midX - size.width / 2,
                y: anchorRectOnScreen.minY - size.height - 4
            )
            let canShowAbove = anchorRectOnScreen.maxY + 4 + size.height <= visibleFrame.maxY - margin
            let canShowBelow = anchorRectOnScreen.minY - 4 - size.height >= visibleFrame.minY + margin
            if !canShowBelow && canShowAbove {
                origin.y = anchorRectOnScreen.maxY + 4
            }
        }

        origin.x = min(max(origin.x, visibleFrame.minX + margin), visibleFrame.maxX - size.width - margin)
        origin.y = min(max(origin.y, visibleFrame.minY + margin), visibleFrame.maxY - size.height - margin)

        return NSRect(origin: origin, size: size)
    }
}
