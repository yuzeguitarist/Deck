// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

class OrbitPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(contentRect: contentRect, styleMask: style, backing: backingStoreType, defer: flag)

        self.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.maximumWindow)))
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.ignoresMouseEvents = false
        self.acceptsMouseMovedEvents = true
        self.isMovableByWindowBackground = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.hidesOnDeactivate = false
        self.isFloatingPanel = true
        self.becomesKeyOnlyIfNeeded = false
        self.sharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
    }
}

final class OrbitWindowController: NSObject {
    static let shared = OrbitWindowController()

    private var panel: OrbitPanel?
    private let ringCoordinator = OrbitRingCoordinator()
    private var localEventMonitor: Any?
    private var globalEventMonitor: Any?
    private var keyEventTap: CFMachPort?
    private var keyEventRunLoopSource: CFRunLoopSource?
    private var isShowing = false

    private override init() {
        super.init()
    }

    @MainActor
    func configureWindowSharing() {
        panel?.sharingType = DeckUserDefaults.showDuringScreenShare ? .readOnly : .none
    }

    @MainActor
    func show(at mousePosition: CGPoint) {
        guard !isShowing else { return }
        isShowing = true

        let anchorPosition = anchorPosition(for: mousePosition)
        let excludingProcessIdentifier = currentContextProcessIdentifier()
        ringCoordinator.prepareForShow(
            at: anchorPosition,
            contextAppId: nil,
            excludingProcessIdentifier: excludingProcessIdentifier
        )

        guard ringCoordinator.appViewModel.appCount > 0 else {
            isShowing = false
            return
        }

        createPanel(anchorPosition: anchorPosition)
        guard panel != nil else {
            isShowing = false
            return
        }
        setupEventMonitors()

        print("OrbitWindowController: Showing with \(ringCoordinator.appViewModel.appCount) apps")
    }

    @MainActor
    func hide(activateSelected: Bool = false) {
        guard isShowing else { return }

        if activateSelected {
            let activated = ringCoordinator.appViewModel.activateSelectedApp()
            print("OrbitWindowController: Activated app: \(activated)")
        }

        closePanel()
    }

    @MainActor
    private func createPanel(anchorPosition: CGPoint) {
        guard let screen = screenForPoint(anchorPosition) else {
            return
        }

        let appCount = min(ringCoordinator.appViewModel.appCount, OrbitConfig.maxVisibleCards)
        let size = ArcLayout.windowSize(forAppCount: max(appCount, 6))
        let windowSize = CGSize(width: size, height: size)

        let windowOrigin = NSPoint(
            x: anchorPosition.x - windowSize.width / 2,
            y: anchorPosition.y - windowSize.height / 2
        )
        let screenFrame = screen.visibleFrame
        let clampedOrigin = NSPoint(
            x: windowSize.width >= screenFrame.width
                ? screenFrame.minX
                : min(max(windowOrigin.x, screenFrame.minX), screenFrame.maxX - windowSize.width),
            y: windowSize.height >= screenFrame.height
                ? screenFrame.minY
                : min(max(windowOrigin.y, screenFrame.minY), screenFrame.maxY - windowSize.height)
        )

        let panel = OrbitPanel(
            contentRect: NSRect(origin: clampedOrigin, size: windowSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        let hostingView = NSHostingView(
            rootView: OrbitRingContainerView(coordinator: ringCoordinator) { [weak self] in
                Task { @MainActor in
                    self?.hide(activateSelected: false)
                }
            }
        )
        hostingView.frame = NSRect(origin: .zero, size: windowSize)
        hostingView.autoresizingMask = [.width, .height]

        panel.contentView = hostingView
        panel.orderFrontRegardless()
        panel.makeKey()

        self.panel = panel
    }

    private func anchorPosition(for mousePosition: CGPoint) -> CGPoint {
        guard OrbitConfig.lockRingToScreenCenter else { return mousePosition }
        guard let screen = screenForPoint(mousePosition) else { return mousePosition }
        let screenFrame = screen.visibleFrame
        return CGPoint(x: screenFrame.midX, y: screenFrame.midY)
    }

    private func screenForPoint(_ point: CGPoint) -> NSScreen? {
        let screens = NSScreen.screens
        return screens.first { screen in
            screen.frame.contains(point)
        } ?? NSScreen.main ?? screens.first
    }

    private func currentContextProcessIdentifier() -> pid_t? {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else {
            return nil
        }

        if frontmost.bundleIdentifier == Bundle.main.bundleIdentifier {
            return nil
        }

        return frontmost.processIdentifier
    }

    private func closePanel() {
        isShowing = false
        removeEventMonitors()
        panel?.orderOut(nil)
        panel = nil
        HotKeyService.shared.notifyOrbitDismissed()
    }

    private func setupEventMonitors() {
        if keyEventTap == nil {
            let eventMask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
            let selfPtr = Unmanaged.passUnretained(self).toOpaque()

            keyEventTap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: eventMask,
                callback: { _, type, event, refcon in
                    guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                    let controller = Unmanaged<OrbitWindowController>.fromOpaque(refcon).takeUnretainedValue()

                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        controller.reenableKeyEventTapIfNeeded()
                        return Unmanaged.passUnretained(event)
                    }

                    guard controller.isShowing else {
                        return Unmanaged.passUnretained(event)
                    }

                    guard type == .keyDown else {
                        return Unmanaged.passUnretained(event)
                    }

                    if let nsEvent = NSEvent(cgEvent: event) {
                        controller.handleAppKeyEvent(nsEvent)
                        return nil
                    }

                    return Unmanaged.passUnretained(event)
                },
                userInfo: selfPtr
            )
        }

        if let tap = keyEventTap, keyEventRunLoopSource == nil {
            keyEventRunLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        }

        if let source = keyEventRunLoopSource, let tap = keyEventTap {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
        } else {
            globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                self?.handleAppKeyEvent(event)
            }

            localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                self?.handleAppKeyEvent(event)
                return nil
            }
        }
    }

    private func reenableKeyEventTapIfNeeded() {
        if let tap = keyEventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    private func handleAppKeyEvent(_ event: NSEvent) {
        if event.keyCode == 53 { // Esc
            Task { @MainActor in
                self.hide(activateSelected: false)
            }
            return
        }

        if event.keyCode == 36 { // Enter
            Task { @MainActor in
                self.hide(activateSelected: true)
            }
            return
        }

        Task { @MainActor in
            let result = self.ringCoordinator.appViewModel.handleKeyPress(
                event.keyCode,
                characters: event.characters,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                modifierFlags: event.modifierFlags
            )
            if result == .activateAndDismiss {
                self.hide(activateSelected: false)
            }
        }
    }

    private func removeEventMonitors() {
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
        if let monitor = globalEventMonitor {
            NSEvent.removeMonitor(monitor)
            globalEventMonitor = nil
        }
        if let tap = keyEventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = keyEventRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            keyEventRunLoopSource = nil
        }
    }
}
