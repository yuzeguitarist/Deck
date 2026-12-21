// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit

extension HistoryListView {
    func setupScrollWheelHandler() {
        guard interaction.scrollMonitor == nil else { return }
        
        interaction.scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [self] event in
            return handleScrollWheel(event)
        }
    }
    
    func cleanupScrollWheelHandler() {
        if let monitor = interaction.scrollMonitor {
            NSEvent.removeMonitor(monitor)
            interaction.scrollMonitor = nil
        }
        interaction.historyScrollView = nil
        interaction.resetRoutedScroll()
        interaction.previousPageLoadTask?.cancel()
        interaction.previousPageLoadTask = nil
    }
    
    func handleScrollWheel(_ event: NSEvent) -> NSEvent? {
        // 1) Only handle events for our own panel window.
        guard event.window === MainWindowController.shared.window else { return event }

        // 2) Only handle when the pointer is actually hovering the history scroll view.
        guard let scrollView = interaction.historyScrollView,
              scrollView.window === event.window else {
            return event
        }

        let pointInScrollView = scrollView.convert(event.locationInWindow, from: nil)
        guard scrollView.bounds.contains(pointInScrollView) else {
            interaction.resetRoutedScroll()
            return event
        }
        if pagingReadyPublication != dataStore.searchPublicationSerial,
           event.momentumPhase.isEmpty, event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
            allowPagingForCurrentPublication()
        }

        // Vertical mode: let the ScrollView handle vertical scrolling naturally; do not intercept.
        if vm.layoutMode == .vertical {
            interaction.resetRoutedScroll()
            loadNewerPageIfNeededPreservingVerticalScroll(scrollView: scrollView)
            return event
        }

        // 3) Horizontal mode: route the vertical wheel delta to the horizontal axis, but let NSScrollView
        // handle edges and elasticity itself. Do not setBoundsOrigin + clamp manually, or AppKit's
        // horizontalScrollElasticity never takes effect and the edges feel stuck.
        let horizontalDelta = Self.horizontalScrollDelta(for: event)
        if shouldUseDeterministicNewerPaging(for: horizontalDelta) {
            interaction.resetRoutedScroll()
            scrollHistoryTailWindow(by: horizontalDelta, in: scrollView)
            return nil
        }

        return Self.routeHorizontalWheelEvent(event, horizontalDelta: horizontalDelta, interaction: interaction)
    }

    static func horizontalScrollDelta(for event: NSEvent) -> CGFloat {
        HistoryWheelDelta.points(
            x: event.scrollingDeltaX, y: event.scrollingDeltaY,
            precise: event.hasPreciseScrollingDeltas, inverted: event.isDirectionInvertedFromDevice
        )
    }

    func shouldUseDeterministicNewerPaging(for horizontalDelta: CGFloat) -> Bool {
        horizontalDelta < 0 && dataStore.hasNewerDataBeforeCurrentWindow
    }

    func scrollHistoryTailWindow(by delta: CGFloat, in scrollView: NSScrollView) {
        guard let documentView = scrollView.documentView else { return }

        let clipView = scrollView.contentView
        var origin = clipView.bounds.origin

        // Ctrl+E replaces the visible list with a tail window. Its left edge is a
        // temporary boundary, not the real newest edge, so do not hand this path
        // to AppKit rubber-band scrolling; page newer records deterministically.
        origin.x += delta

        let maxX = max(0, documentView.bounds.width - clipView.bounds.width)
        origin.x = min(max(origin.x, 0), maxX)

        clipView.setBoundsOrigin(origin)
        scrollView.reflectScrolledClipView(clipView)

        loadNewerPageIfNeededPreservingHorizontalScroll(scrollView: scrollView)
    }

    static func routeHorizontalWheelEvent(
        _ event: NSEvent, horizontalDelta: CGFloat, interaction: HistoryListInteractionState
    ) -> NSEvent? {
        let phase = event.phase
        let momentumPhase = event.momentumPhase
        let isPrecise = event.hasPreciseScrollingDeltas
        // NSScrollView already moves the origin by -scrollingDeltaX. Preserve the native event in that case.
        if isPrecise, horizontalDelta == -event.scrollingDeltaX {
            if horizontalDelta != 0 || !phase.isEmpty || !momentumPhase.isEmpty {
                interaction.resetRoutedScroll()
            }
            return event
        }
        guard horizontalDelta != 0 else { return event }

        let startsGesture = phase.contains(.began) || momentumPhase.contains(.began)
        let timestamp = event.timestamp
        // Phase-less smoothing events still form short bursts. Keep their rounding remainder
        // without carrying it into a later gesture or an ordinary mouse detent.
        let continuesBurst = interaction.lastRoutedScrollTimestamp.map { timestamp - $0 <= 0.25 } ?? false
        let remainder = isPrecise && !startsGesture && continuesBurst ? interaction.routedScrollRemainder : 0
        let eventDelta = -horizontalDelta + remainder
        let routedDelta = Int64(eventDelta.rounded())
        let endsGesture = !phase.intersection([.ended, .cancelled]).isEmpty
            || !momentumPhase.intersection([.ended, .cancelled]).isEmpty
        if isPrecise && !endsGesture {
            interaction.routedScrollRemainder = eventDelta - CGFloat(routedDelta)
            interaction.lastRoutedScrollTimestamp = timestamp
        } else {
            interaction.resetRoutedScroll()
        }
        guard routedDelta != 0 || !phase.isEmpty || !momentumPhase.isEmpty else { return nil }
        guard let cgEvent = event.cgEvent?.copy() else { return event }

        // Match a native pixel event: the fixed delta is in lines, and the point delta
        // is in points. Writing the coarse delta also modifies the other fields.
        let pointsPerLine: Int64 = 10
        let wholeLines = routedDelta / pointsPerLine
        let coarseDelta = wholeLines == 0 ? routedDelta.signum() : wholeLines
        let lineDelta = Double(routedDelta) / Double(pointsPerLine)

        cgEvent.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        cgEvent.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
        cgEvent.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: coarseDelta)
        cgEvent.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
        cgEvent.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: lineDelta)
        cgEvent.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: 0)
        cgEvent.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: routedDelta)

        return NSEvent(cgEvent: cgEvent) ?? event
    }

    func isHorizontalScrollPositionSettled(in scrollView: NSScrollView) -> Bool {
        guard let documentView = scrollView.documentView else { return false }

        let clipBounds = scrollView.contentView.bounds
        let maxX = max(0, documentView.bounds.width - clipBounds.width)
        return clipBounds.origin.x >= -0.5 && clipBounds.origin.x <= maxX + 0.5
    }

    func loadNewerPageIfNeededPreservingHorizontalScroll(scrollView: NSScrollView) {
        guard dataStore.hasNewerDataBeforeCurrentWindow else { return }
        guard interaction.previousPageLoadTask == nil else { return }
        guard let documentView = scrollView.documentView else { return }
        guard isHorizontalScrollPositionSettled(in: scrollView) else { return }

        let prefetchThreshold = max(vm.horizontalCardSize + Const.cardSpace * 2, 320)
        let currentOriginX = scrollView.contentView.bounds.origin.x
        guard currentOriginX <= prefetchThreshold else { return }

        let oldDocumentWidth = documentView.bounds.width
        let searchSerial = dataStore.searchSerial
        interaction.previousPageLoadTask = Task { @MainActor in
            defer { interaction.previousPageLoadTask = nil }
            let didLoad = await dataStore.loadNewerPageBeforeCurrentWindow()
            guard didLoad, !Task.isCancelled else { return }

            await Task.yield()
            try? await Task.sleep(nanoseconds: 16_000_000)

            guard !Task.isCancelled, dataStore.searchSerial == searchSerial,
                  let activeScrollView = interaction.historyScrollView,
                  activeScrollView === scrollView,
                  let activeDocumentView = activeScrollView.documentView else {
                return
            }

            let widthDelta = max(0, activeDocumentView.bounds.width - oldDocumentWidth)
            guard widthDelta > 0 else { return }

            let clipView = activeScrollView.contentView
            guard isHorizontalScrollPositionSettled(in: activeScrollView) else { return }
            var adjustedOrigin = clipView.bounds.origin
            adjustedOrigin.x += widthDelta

            let maxX = max(0, activeDocumentView.bounds.width - clipView.bounds.width)
            adjustedOrigin.x = min(max(adjustedOrigin.x, 0), maxX)
            clipView.setBoundsOrigin(adjustedOrigin)
            activeScrollView.reflectScrolledClipView(clipView)
        }
    }

    func loadNewerPageIfNeededPreservingVerticalScroll(scrollView: NSScrollView) {
        guard dataStore.hasNewerDataBeforeCurrentWindow else { return }
        guard interaction.previousPageLoadTask == nil else { return }
        guard let documentView = scrollView.documentView else { return }

        let prefetchThreshold: CGFloat = 320
        guard scrollView.contentView.bounds.origin.y <= prefetchThreshold else { return }

        let oldDocumentHeight = documentView.bounds.height
        let searchSerial = dataStore.searchSerial
        interaction.previousPageLoadTask = Task { @MainActor in
            defer { interaction.previousPageLoadTask = nil }
            let didLoad = await dataStore.loadNewerPageBeforeCurrentWindow()
            guard didLoad, !Task.isCancelled else { return }

            await Task.yield()
            try? await Task.sleep(nanoseconds: 16_000_000)

            guard !Task.isCancelled, dataStore.searchSerial == searchSerial,
                  let activeScrollView = interaction.historyScrollView,
                  activeScrollView === scrollView,
                  let activeDocumentView = activeScrollView.documentView else {
                return
            }

            let heightDelta = max(0, activeDocumentView.bounds.height - oldDocumentHeight)
            guard heightDelta > 0 else { return }

            let clipView = activeScrollView.contentView
            var adjustedOrigin = clipView.bounds.origin
            adjustedOrigin.y += heightDelta

            let maxY = max(0, activeDocumentView.bounds.height - clipView.bounds.height)
            adjustedOrigin.y = min(max(adjustedOrigin.y, 0), maxY)
            clipView.setBoundsOrigin(adjustedOrigin)
            activeScrollView.reflectScrolledClipView(clipView)
        }
    }
}
