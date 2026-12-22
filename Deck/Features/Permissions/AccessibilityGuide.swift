// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Shows how to add Deck beside System Settings until permission is granted or the window is gone.
@MainActor
final class AccessibilityGuide {
    static let shared = AccessibilityGuide()

    private let model = AccessibilityGuideModel()
    private var panel: NSPanel?
    private var task: Task<Void, Never>?
    private var flight: IconFlight?
    /// From the first moment the panel is there and drawn, but it cannot be seen before System Settings stands still.
    private var isShown = false
    /// Where the panel is or is going to.
    private var place = CGRect.zero
    /// System Settings as it was seen last, since when, and whether the mouse held it.
    private var settings = CGRect.null
    private var settingsSince = ContinuousClock.now
    private var wasHeld = false
    private var onGranted: (() -> Void)?

    /// What the guide sees of the Mac. A check has a window that stands in for System Settings.
    struct Surroundings {
        var openSettings: @MainActor () -> Void = { AccessibilityPermission.openSettings() }
        var settingsFrame: @MainActor () -> CGRect? = { SystemSettingsWindow.frame() }
        var isSettingsInFront: @MainActor () -> Bool = { SystemSettingsWindow.isInFront }
        var mayStay: @MainActor () -> Bool = { SystemSettingsWindow.isOrDeckIsInFront }
        var permission: @MainActor () -> PastePermission = { .current }
        var usesAddButton = PastePermission.pane == .protectionOverride
        var mouseDown: @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 }
        var forget: @MainActor () async -> Void = { await AccessibilityPermission.forget() }
        var level = NSWindow.Level.floating
    }

    var surroundings = Surroundings()

    private init() {
        model.onClose = { [weak self] in self?.stop() }
    }

    /// Deck's icon flies to the guide from `icon`, a frame on the screen. `onGranted` is called once the permission is there.
    func start(from icon: CGRect? = nil, onGranted: (() -> Void)? = nil) {
        stop()
        guard surroundings.permission() != .granted else {
            onGranted?()
            return
        }
        self.onGranted = onGranted
        surroundings.openSettings()
        prepare(from: icon)
        task = Task { await run() }
    }

    func stop() {
        task?.cancel()
        task = nil
        onGranted = nil
        flight?.cancel()
        flight = nil
        panel?.orderOut(nil)
        panel = nil
        isShown = false
        settings = .null
        wasHeld = false
        model.reset()
    }

    /// The first glass, the first text and the first icon take their time. They have it until System Settings is there.
    private func prepare(from icon: CGRect?) {
        place = panelFrame(beside: surroundings.settingsFrame() ?? NSScreen.main?.visibleFrame ?? .zero)
        let panel = makePanel(frame: place)
        panel.alphaValue = 0.01
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        self.panel = panel
        if let icon, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            flight = IconFlight(from: icon, like: panel)
        } else {
            model.hasIcon = true
        }
    }

    private func run() async {
        let prepared = ContinuousClock.now
        // System Settings may take a while to open, and less to be closed.
        var patience = ContinuousClock.now + .seconds(20)
        var lastInFront = ContinuousClock.now
        while !Task.isCancelled {
            let permission = surroundings.permission()
            if permission == .granted {
                let granted = onGranted
                stop()
                granted?()
                return
            }
            model.isLimited = permission == .limited
            // For a moment of the switch no app is in front.
            if surroundings.mayStay() { lastInFront = .now }
            let isAway = lastInFront + .milliseconds(300) < .now
            if isAway, !isShown { flight?.hide() }
            if let window = surroundings.settingsFrame(), let panel {
                patience = .now + .seconds(isShown ? 2 : 20)
                if isShown {
                    if surroundings.mayStay() { follow(window, with: panel) } else { panel.orderOut(nil) }
                } else if window != settings || !surroundings.isSettingsInFront() {
                    // It zooms open and its frame with it, or the switch from Deck to it is not over.
                    settings = window
                    settingsSince = .now
                    move(panel, to: panelFrame(beside: window), animated: false)
                } else if max(settingsSince + .milliseconds(120), prepared + .milliseconds(350)) < .now {
                    await show(panel)
                }
            } else {
                if isShown { panel?.orderOut(nil) }
                if ContinuousClock.now > patience { return stop() }
            }
            if !surroundings.usesAddButton { await helpIfDropWasInVain() }
            // Often while a window may be dragged or is awaited, seldom else.
            let interval: Duration = (!isShown && !isAway) || isWindowHeld ? .milliseconds(16) : .milliseconds(200)
            try? await Task.sleep(for: interval)
        }
    }

    /// macOS keeps the entry of a Deck with another signature, and takes a drop without a change. Without that entry it works.
    private func helpIfDropWasInVain() async {
        guard let dropped = model.droppedAt, dropped + .seconds(1.5) < .now else { return }
        model.droppedAt = nil
        await surroundings.forget()
        guard !Task.isCancelled, surroundings.permission() != .granted else { return }
        withAnimation(.smooth(duration: 0.25)) { model.wasInVain = true }
    }

    private var isWindowHeld: Bool { surroundings.mouseDown() && !model.isDragging }

    /// Stays with a window that is dragged, and glides after one that went elsewhere by itself. It stays for anything less: System
    /// Settings changes its height a little when its content is there.
    private func follow(_ window: CGRect, with panel: NSPanel) {
        if !panel.isVisible { panel.orderFrontRegardless() }
        let frame = panelFrame(beside: window)
        let isHeld = isWindowHeld
        if isHeld || wasHeld, window != settings {
            move(panel, to: frame, animated: false)
        } else if max(abs(frame.minX - place.minX), abs(frame.minY - place.minY)) > 24 {
            move(panel, to: frame, animated: true)
        }
        settings = window
        wasHeld = isHeld
    }

    private func move(_ panel: NSPanel, to frame: CGRect, animated: Bool) {
        place = frame
        guard animated else { return panel.setFrame(frame, display: true) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().setFrame(frame, display: true)
        }
    }

    private func show(_ panel: NSPanel) async {
        isShown = true
        panel.ignoresMouseEvents = false
        guard let flight else { return fadeIn(panel, for: 0.25) }
        let target = AccessibilityGuideView.iconFrame.offsetBy(dx: place.minX, dy: place.minY)
        // There before the icon is.
        fadeIn(panel, for: flight.duration(to: target) * 0.6)
        await flight.fly(to: target)
        guard !Task.isCancelled else { return }
        model.hasIcon = true
        try? await Task.sleep(for: .milliseconds(50))
        flight.leave()
    }

    private func fadeIn(_ panel: NSPanel, for seconds: Double) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = seconds
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().alphaValue = 1
        }
    }

    private func panelFrame(beside window: CGRect) -> CGRect {
        let screen = NSScreen.screens.max { $0.frame.intersection(window).area < $1.frame.intersection(window).area }
        let margin = AccessibilityGuideView.margin
        return GuidePlacement.frame(
            size: AccessibilityGuideView.size, window: window, screen: (screen?.visibleFrame ?? window).insetBy(dx: 8, dy: 8),
            keepFooterClear: surroundings.usesAddButton
        ).insetBy(dx: -margin, dy: -margin)
    }

    private func makePanel(frame: CGRect) -> NSPanel {
        let panel = ClearGlassPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = surroundings.level
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The glass has a shadow of its own.
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        // Stage Manager puts an app's windows away when another app comes to the front. This one stays with System Settings.
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: AccessibilityGuideView(model: model, usesAddButton: surroundings.usesAddButton))
        host.sizingOptions = []
        panel.contentView = host
        return panel
    }

    #if DEBUG
    var window: NSWindow? { panel }
    var flightWindows: [NSWindow] { flight.map { [$0.window] } ?? [] }

    /// As if the person had dropped Deck on the list.
    func drop() {
        model.drop()
    }

    var asksForAnotherDrop: Bool { model.wasInVain }
    #endif
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}
