// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

final class TagChipContextMenuHostView: NSView {
    private static let registeredHosts = NSHashTable<TagChipContextMenuHostView>.weakObjects()
    private static var sharedRightClickMonitor: Any?
    private static var sharedControlClickMonitor: Any?

    private weak var hostView: NSView?
    private var makeEntries: (@MainActor () -> [SettingsMenuEntry])?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        attachHostViewIfPossible()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            Self.unregister(self)
        } else {
            attachHostViewIfPossible()
        }
    }

    func updateMenuFactory(_ makeEntries: @escaping @MainActor () -> [SettingsMenuEntry]) {
        self.makeEntries = makeEntries
        attachHostViewIfPossible()
    }

    private func attachHostViewIfPossible() {
        guard window != nil, let resolvedHostView = resolveHostView() else {
            Self.unregister(self)
            return
        }

        hostView = resolvedHostView
        Self.register(self)
    }

    private func resolveHostView() -> NSView? {
        var cursor = superview
        while let view = cursor {
            let w = view.bounds.width
            let h = view.bounds.height
            if !view.isHidden, w >= 20, h >= 16, w <= 420, h <= 120 {
                return view
            }
            cursor = view.superview
        }
        return superview
    }

    private func handleContextClick(_ event: NSEvent) -> Bool {
        guard let hostView,
              let window = hostView.window,
              event.window === window else {
            return false
        }

        let pointInHost = hostView.convert(event.locationInWindow, from: nil)
        guard hostView.bounds.contains(pointInHost) else { return false }

        PanelMenu.shared.open(makeEntries?() ?? [], for: event)
        return true
    }

    /// Opens the menu of the tag at a place in the window, for a finger that rests there. Answers whether it has one.
    static func openMenu(at place: NSPoint, in window: NSWindow) -> Bool {
        let host = registeredHosts.allObjects.first { host in
            host.hostView.map { $0.window === window && $0.bounds.contains($0.convert(place, from: nil)) } ?? false
        }
        guard let entries = host?.makeEntries?(), !entries.isEmpty else { return false }
        PanelMenu.shared.open(entries, at: place, in: window)
        return true
    }

    private static func register(_ host: TagChipContextMenuHostView) {
        registeredHosts.add(host)
        installSharedMonitorsIfNeeded()
    }

    private static func unregister(_ host: TagChipContextMenuHostView) {
        registeredHosts.remove(host)
        if registeredHosts.allObjects.isEmpty {
            uninstallSharedMonitors()
        }
    }

    private static func dispatchClick(_ event: NSEvent, requireControl: Bool) -> NSEvent? {
        if requireControl && !event.modifierFlags.contains(.control) {
            return event
        }
        let hosts = registeredHosts.allObjects
        if hosts.isEmpty {
            uninstallSharedMonitors()
            return event
        }
        for host in hosts where host.handleContextClick(event) {
            return nil
        }
        return event
    }

    private static func installSharedMonitorsIfNeeded() {
        if sharedRightClickMonitor == nil {
            sharedRightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { event in
                dispatchClick(event, requireControl: false)
            }
        }
        if sharedControlClickMonitor == nil {
            sharedControlClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                dispatchClick(event, requireControl: true)
            }
        }
    }

    private static func uninstallSharedMonitors() {
        if let monitor = sharedRightClickMonitor {
            NSEvent.removeMonitor(monitor)
            sharedRightClickMonitor = nil
        }
        if let monitor = sharedControlClickMonitor {
            NSEvent.removeMonitor(monitor)
            sharedControlClickMonitor = nil
        }
    }

    deinit {
        MainActor.assumeIsolated {
            Self.unregister(self)
        }
    }
}
