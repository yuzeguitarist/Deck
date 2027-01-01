// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Shows the tip of what the pointer rests on, in a window of its own above the chat window.
final class AIChatTips {
    static let shared = AIChatTips()

    private(set) var window: NSWindow?
    private weak var place: AIChatTipPlace?
    private var waiting: Task<Void, Never>?
    private var monitor: Any?
    private var touches: TouchMonitor?
    private var hiddenAt: TimeInterval = 0

    /// Long enough not to be in the way of someone who knows where to click.
    private static let delay: Duration = .milliseconds(650)
    /// Going on from one button to the next, the person is looking for one.
    private static let nextDelay: Duration = .milliseconds(60)
    private static let gap: CGFloat = 6

    private init() {}

    func rest(at place: AIChatTipPlace) {
        let isLooking = window != nil || ProcessInfo.processInfo.systemUptime - hiddenAt < 0.4
        hide()
        self.place = place
        guard place.tip != nil else { return }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: isLooking ? Self.nextDelay : Self.delay)
            if !Task.isCancelled { self?.show() }
        }
    }

    func leave(_ place: AIChatTipPlace) {
        guard place === self.place else { return }
        hide()
        self.place = nil
    }

    func changed(place: AIChatTipPlace) {
        guard place === self.place, window != nil else { return }
        if place.tip == nil { hide() } else { show() }
    }

    private func show() {
        guard let place, let tip = place.tip, let parent = place.window, let screen = parent.screen else { return }
        let isNew = window == nil
        close()
        // Not over an open menu, the only other window that hangs on this one.
        guard parent.childWindows?.isEmpty ?? true else { return }
        let button = parent.convertToScreen(place.convert(place.bounds, to: nil))
        let seen = NSHostingController(rootView: AIChatTipView(tip: tip)).sizeThatFits(in: CGSize(width: 1_000, height: 1_000))
        let frame = Self.frame(of: seen, at: button, isBelow: place.isBelow, in: screen.visibleFrame)
        let window = AIChatTipWindow(
            contentRect: frame.insetBy(dx: -AIChatMetrics.shadowInset, dy: -AIChatMetrics.shadowInset), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = parent.level
        window.collectionBehavior = parent.collectionBehavior
        window.sharingType = parent.sharingType
        window.appearance = parent.effectiveAppearance
        // In a view that could also be smaller, the window would make itself smaller.
        window.contentView = NSView(frame: CGRect(origin: .zero, size: window.frame.size))
        let view = AIChatHostingView(rootView: AIChatTipView(tip: tip).frame(width: seen.width, height: seen.height).padding(AIChatMetrics.shadowInset))
        view.frame = CGRect(origin: .zero, size: window.frame.size)
        window.contentView?.addSubview(view)
        parent.addChildWindow(window, ordered: .above)
        self.window = window
        observe(parent)
        guard isNew, !AIChatMotion.isReduced else { return }
        window.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            window.animator().alphaValue = 1
        }
    }

    /// Above the button or below it, wherever there is room, and never over the edge of the screen.
    static func frame(of size: CGSize, at button: CGRect, isBelow: Bool, in visible: CGRect) -> CGRect {
        let bounds = visible.insetBy(dx: 8, dy: 8)
        let above = button.maxY + gap, below = button.minY - gap - size.height
        let fitsAbove = above + size.height <= bounds.maxY, fitsBelow = below >= bounds.minY
        let x = min(max(button.midX - size.width / 2, bounds.minX), bounds.maxX - size.width)
        return CGRect(x: x.rounded(), y: (isBelow ? fitsBelow || !fitsAbove : !fitsAbove && fitsBelow) ? below : above, width: size.width, height: size.height)
    }

    /// A press, a key or a scroll means the person goes on; the tip comes back when the pointer does.
    private func observe(_ parent: NSWindow) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]) { [weak self] event in
            self?.hide()
            return event
        }
        touches = parent.contentView.map { TouchMonitor.touches(on: $0) { [weak self] _ in self?.hide() } }
    }

    func hide() {
        waiting?.cancel()
        waiting = nil
        guard window != nil else { return }
        hiddenAt = ProcessInfo.processInfo.systemUptime
        close()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        touches = nil
    }

    private func close() {
        guard let window else { return }
        self.window = nil
        window.parent?.removeChildWindow(window)
        window.orderOut(nil)
    }
}

private final class AIChatTipWindow: ClearGlassPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
