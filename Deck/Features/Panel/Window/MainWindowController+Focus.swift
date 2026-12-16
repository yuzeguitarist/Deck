// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension MainWindowController {
    func setOverlayActive(_ active: Bool) {
        overlayGuard.setOverlayActive(active)
    }

    func beginContextMenuOverlay() {
        overlayGuard.beginContextMenu()
    }

    func endContextMenuOverlay() {
        overlayGuard.endContextMenu()
    }

    func appIdentity(for app: NSRunningApplication?) -> PasteDeliveryGuardCore.AppIdentity? {
        guard let app else { return nil }
        let isDeck = app.bundleIdentifier == Bundle.main.bundleIdentifier
            || app.processIdentifier == ProcessInfo.processInfo.processIdentifier
        return PasteDeliveryGuardCore.AppIdentity(
            pid: app.processIdentifier,
            isDeck: isDeck,
            isTerminated: app.isTerminated
        )
    }

    func resolvePreAppForShow(
        pending: NSRunningApplication?,
        currentFrontmost: NSRunningApplication?,
        previous: NSRunningApplication?
    ) -> NSRunningApplication? {
        let resolved = PasteDeliveryGuardCore.resolvePreAppOnShow(
            pendingPreApp: appIdentity(for: pending),
            currentFrontmost: appIdentity(for: currentFrontmost),
            previousPreApp: appIdentity(for: previous)
        )
        guard let resolved else { return nil }
        for candidate in [pending, currentFrontmost, previous] {
            if let candidate, candidate.processIdentifier == resolved.pid {
                return candidate
            }
        }
        return nil
    }

    @discardableResult
    func activateTargetApplication(_ app: NSRunningApplication?, forPasteDelivery: Bool) -> Bool {
        let targetIdentity = appIdentity(for: app)
        let frontmost = NSWorkspace.shared.frontmostApplication
        let frontmostIdentity = appIdentity(for: frontmost)
        let hasOtherDeckKeyWindow = NSApp.keyWindow != nil && NSApp.keyWindow !== window
        let step = PasteDeliveryGuardCore.planReturnToPreviousApp(
            target: targetIdentity,
            frontmost: frontmostIdentity,
            deckIsActive: NSApp.isActive,
            hasOtherDeckKeyWindow: hasOtherDeckKeyWindow,
            forPasteDelivery: forPasteDelivery
        )
        switch step {
        case .skip:
            if let app, frontmost?.processIdentifier == app.processIdentifier {
                return true
            }
            return false
        case .yieldThenActivate:
            guard let app else { return false }
            NSApp.yieldActivation(to: app)
            return app.activate(options: [.activateAllWindows])
        case .activateDirectly:
            guard let app else { return false }
            return app.activate(options: [.activateAllWindows])
        }
    }

    func updateAdaptiveInitialPageSizeHint(for screen: NSScreen?) {
        guard let screen else { return }
        let visibleFrame = screen.visibleFrame
        let metrics: HistoryViewportPagingPolicy.InitialPageMetrics
        if vm.layoutMode == .vertical {
            let pitch = vm.usesCompactRows
                ? Double(Const.verticalCompactRowHeight + Const.verticalCompactRowSpace)
                : Double(Const.verticalRowHeight + Const.verticalRowSpace)
            let insets = Double(Const.verticalFloatingTopBarReservedHeight + 50)
            metrics = .init(viewportExtent: Double(visibleFrame.height), itemPitch: pitch, insetOverhead: insets)
        } else {
            let pitch = Double(vm.horizontalCardSize + Const.cardSpace)
            metrics = .init(
                viewportExtent: Double(visibleFrame.width),
                itemPitch: pitch,
                insetOverhead: Double(Const.cardSpace * 2)
            )
        }
        DeckDataStore.shared.adaptivePresentationPageSizeHint = HistoryViewportPagingPolicy.adaptiveInitialPageSize(for: metrics)
    }
}
