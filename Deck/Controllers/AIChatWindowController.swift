// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore
import SwiftUI

enum AIChatPanelResizeAnchor {
    case bottomFixed
    case topFixed
}

private final class AIChatPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    // Use performKeyEquivalent so shortcuts work even in nonactivatingPanel
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if handleStandardEditingShortcut(event, modifiers: modifiers) {
            return true
        }

        // Esc: first dismiss sidebar search, then close the panel
        if event.keyCode == 53 {
            if AIChatSidebarSearchState.shared.isFocused {
                NotificationCenter.default.post(name: .aiChatDismissSidebarSearch, object: nil)
                return true
            }
            AIChatWindowController.shared.hide()
            return true
        }

        if modifiers == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            AIChatWindowController.shared.hide()
            return true
        }

        if modifiers == .command,
           event.charactersIgnoringModifiers?.lowercased() == "n" {
            NotificationCenter.default.post(name: .aiChatNewConversation, object: nil)
            return true
        }

        return super.performKeyEquivalent(with: event)
    }

    private func handleStandardEditingShortcut(_ event: NSEvent, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let key = event.charactersIgnoringModifiers?.lowercased() else {
            return false
        }

        switch (key, modifiers) {
        case ("x", .command):
            return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
        case ("c", .command):
            return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
        case ("v", .command):
            return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
        case ("a", .command):
            return NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: self)
        default:
            return false
        }
    }
}

extension Notification.Name {
    static let aiChatNewConversation = Notification.Name("aiChatNewConversation")
    static let aiChatDismissSidebarSearch = Notification.Name("aiChatDismissSidebarSearch")
    static let aiChatWillClose = Notification.Name("aiChatWillClose")
}

@MainActor
final class AIChatPanelPresentation: NSObject {
    private(set) var isActive = true

    func end() {
        guard isActive else { return }
        isActive = false
        NotificationCenter.default.post(name: .aiChatWillClose, object: self)
    }
}

/// Lightweight box to track sidebar search focus state across SwiftUI ↔ AppKit boundary.
final class AIChatSidebarSearchState {
    static let shared = AIChatSidebarSearchState()
    var isFocused = false
}

@MainActor
final class AIChatWindowController: NSWindowController {
    static let shared = AIChatWindowController()

    private let idleWidth: CGFloat = 680
    private let idleHeight: CGFloat = 68
    private let maxHeight: CGFloat = 520
    private var presentation: AIChatPanelPresentation?
    private var resizeTimer: Timer?

    private init() {
        let panel = AIChatPanel(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 68),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        super.init(window: panel)
        setupWindow(panel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    func toggle() {
        guard let window else { return }
        if !window.isVisible {
            show()
            return
        }
        // Already on screen: if the user switched to another app or focus is elsewhere,
        // summon the panel instead of treating ⌘⌥Space as "hide" (prior visible && !key).
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        if !NSApp.isActive || !window.isKeyWindow {
            bringPanelToFront()
            return
        }
        hide()
    }

    /// Activates Deck and focuses the chat panel without rebuilding SwiftUI content.
    private func bringPanelToFront() {
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func show(attachment: AIMessageAttachment? = nil) {
        guard window != nil else { return }
        endPresentation()
        rebuildContent(attachment: attachment)
        // Reset to idle size every time the window opens fresh
        resetToIdleSize()
        placeAtCenter()
        bringPanelToFront()
        AIService.shared.prepareAgentForNewChat()
    }

    func showForClipboardItem(_ item: ClipboardItem) {
        MainWindowController.shared.dismissPanelAndRestoreFocus { [weak self] in
            self?.show(attachment: AIMessageAttachment.fromClipboardItem(item))
        }
    }

    func hide() {
        endPresentation()
        guard let window else { return }
        window.orderOut(nil)

        // The close button may still be executing in the current host.
        guard let hosting = window.contentView as? NSHostingView<AIChatView> else { return }
        DispatchQueue.main.async { [weak window, weak hosting] in
            guard let window, let hosting, window.contentView === hosting else { return }
            window.contentView = nil
        }
    }

    private func endPresentation() {
        if let presentation {
            presentation.end()
            self.presentation = nil
            AIChatSidebarSearchState.shared.isFocused = false
        }
        resizeTimer?.invalidate()
        resizeTimer = nil
    }

    func resizePanel(to height: CGFloat, anchor: AIChatPanelResizeAnchor = .bottomFixed) {
        guard let window else { return }
        let clampedHeight = min(max(height, idleHeight), maxHeight)
        let currentHeight = window.frame.height
        guard abs(currentHeight - clampedHeight) > 1 else { return }

        resizeTimer?.invalidate()
        resizeTimer = nil

        // Bottom-fixed layout changes can still shrink instantly to avoid jitter
        // when switching between collapsed and expanded states.
        if anchor == .bottomFixed, clampedHeight < currentHeight {
            let frame = Self.frame(
                from: window.frame,
                withHeight: clampedHeight,
                anchor: anchor
            )
            window.setFrame(frame, display: true, animate: false)
            return
        }

        // Drive frame changes manually so SwiftUI always lays out against the
        // actual on-screen geometry instead of Core Animation's model layer.
        let startHeight = currentHeight
        let delta = clampedHeight - startHeight
        let startFrame = window.frame
        let duration: TimeInterval = anchor == .topFixed ? 0.18 : 0.35
        let startTime = CACurrentMediaTime()

        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            let elapsed = CACurrentMediaTime() - startTime
            let t = min(elapsed / duration, 1.0)
            let eased = 1.0 - pow(1.0 - t, 3.0)  // ease-out cubic
            let interpolatedHeight = startHeight + delta * eased
            let frame = Self.frame(
                from: startFrame,
                withHeight: interpolatedHeight,
                anchor: anchor
            )

            var shouldInvalidate = t >= 1.0
            MainActor.assumeIsolated {
                guard let self, let window = self.window else {
                    shouldInvalidate = true
                    return
                }

                window.setFrame(frame, display: true, animate: false)
                if t >= 1.0 {
                    self.resizeTimer = nil
                }
            }

            if shouldInvalidate {
                timer.invalidate()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        resizeTimer = timer
    }

    private func resetToIdleSize() {
        resizeTimer?.invalidate()
        resizeTimer = nil
        guard let window else { return }
        var frame = window.frame
        frame.size = NSSize(width: idleWidth, height: idleHeight)
        window.setFrame(frame, display: false)
    }

    private func setupWindow(_ panel: NSPanel) {
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
    }

    private func rebuildContent(attachment: AIMessageAttachment? = nil) {
        guard let panel = window else { return }

        let presentation = AIChatPanelPresentation()
        self.presentation = presentation
        let chatView = AIChatView(
            presentation: presentation,
            initialAttachment: attachment,
            onClose: { [weak self, weak presentation] in
                guard presentation?.isActive == true else { return }
                self?.hide()
            },
            onRequestResize: { [weak self, weak presentation] height, anchor in
                guard presentation?.isActive == true else { return }
                self?.resizePanel(to: height, anchor: anchor)
            }
        )

        let hosting = NSHostingView(rootView: chatView)
        hosting.frame = panel.contentView?.bounds
            ?? NSRect(origin: .zero, size: panel.contentRect(forFrameRect: panel.frame).size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.invalidateShadow()
    }

    private nonisolated static func frame(from startFrame: NSRect, withHeight height: CGFloat, anchor: AIChatPanelResizeAnchor) -> NSRect {
        var frame = startFrame
        let delta = height - startFrame.height
        frame.size.height = height
        switch anchor {
        case .bottomFixed:
            break
        case .topFixed:
            frame.origin.y -= delta
        }
        return frame
    }

    /// Place at screen lower-center area. The bottom edge stays fixed
    /// so the panel grows upward when expanded.
    private func placeAtCenter() {
        guard let window else { return }
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let target = screen else { return }
        let visible = target.visibleFrame
        let x = visible.midX - window.frame.width / 2
        // Bottom of the panel sits at ~28% from the bottom of the visible area.
        let y = visible.minY + visible.height * 0.15
        window.setFrameOrigin(NSPoint(x: x, y: y))
    }
}
