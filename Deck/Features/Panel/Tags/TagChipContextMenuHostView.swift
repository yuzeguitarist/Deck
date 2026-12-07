// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import SwiftUI

final class TagChipContextMenuHostView: NSView {
    private weak var hostView: NSView?
    private var makeMenu: (@MainActor () -> NSMenu?)?
    private var rightClickMonitor: Any?
    private var controlClickMonitor: Any?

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
        attachHostViewIfPossible()
    }

    func updateMenuFactory(_ makeMenu: @escaping @MainActor () -> NSMenu?) {
        self.makeMenu = makeMenu
        attachHostViewIfPossible()
    }

    private func attachHostViewIfPossible() {
        guard let resolvedHostView = resolveHostView() else { return }

        if hostView !== resolvedHostView {
            uninstallContextTriggers()
            hostView = resolvedHostView
            installContextTriggersIfNeeded()
        }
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

    private func installContextTriggersIfNeeded() {
        guard hostView != nil else { return }

        rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { [weak self] event in
            guard let self else { return event }
            guard let hostView = self.hostView,
                  let window = hostView.window,
                  event.window === window else {
                return event
            }

            let pointInHost = hostView.convert(event.locationInWindow, from: nil)
            guard hostView.bounds.contains(pointInHost) else { return event }

            self.popUpMenu(at: pointInHost)
            return nil
        }

        controlClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self else { return event }
            guard event.modifierFlags.contains(.control),
                  let hostView = self.hostView,
                  let window = hostView.window,
                  event.window === window else {
                return event
            }

            let pointInHost = hostView.convert(event.locationInWindow, from: nil)
            guard hostView.bounds.contains(pointInHost) else { return event }

            self.popUpMenu(at: pointInHost)
            return nil
        }
    }

    private func popUpMenu(at pointInHost: NSPoint) {
        guard let hostView, let menu = makeMenu?() else { return }
        menu.popUp(positioning: nil, at: pointInHost, in: hostView)
    }

    private func uninstallContextTriggers() {
        if let rightClickMonitor {
            NSEvent.removeMonitor(rightClickMonitor)
            self.rightClickMonitor = nil
        }

        if let controlClickMonitor {
            NSEvent.removeMonitor(controlClickMonitor)
            self.controlClickMonitor = nil
        }
    }

    deinit {
        MainActor.assumeIsolated {
            uninstallContextTriggers()
        }
    }
}
