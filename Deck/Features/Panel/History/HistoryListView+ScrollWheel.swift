// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
        let horizontalDelta = vm.layoutMode == .horizontal ? Self.horizontalScrollDelta(for: event) : nil
        let hasMotion = horizontalDelta.map { $0 != 0 } ?? (event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0)
        if pagingReadyPublication != dataStore.searchPublicationSerial, event.momentumPhase.isEmpty, hasMotion {
            allowPagingForCurrentPublication()
        }

        // Vertical mode: let the ScrollView handle vertical scrolling naturally; do not intercept.
        guard let horizontalDelta else {
            interaction.resetRoutedScroll()
            loadNewerPageIfNeededPreservingScroll(in: scrollView)
            return event
        }

        // 3) Horizontal mode: route the vertical wheel delta to the horizontal axis, but let NSScrollView
        // handle edges and elasticity itself. Do not setBoundsOrigin + clamp manually, or AppKit's
        // horizontalScrollElasticity never takes effect and the edges feel stuck.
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
            precise: event.hasPreciseScrollingDeltas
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

        loadNewerPageIfNeededPreservingScroll(in: scrollView)
    }

    static func routeHorizontalWheelEvent(
        _ event: NSEvent, horizontalDelta: CGFloat, interaction: HistoryListInteractionState
    ) -> NSEvent? {
        let phase = event.phase
        let momentumPhase = event.momentumPhase
        let isPrecise = event.hasPreciseScrollingDeltas
        let startsGesture = phase.contains(.began) || momentumPhase.contains(.began)
        let endsGesture = !phase.intersection([.ended, .cancelled]).isEmpty
            || !momentumPhase.intersection([.ended, .cancelled]).isEmpty
        // Measure inactivity across both axes, including phase-less precise events.
        let timestamp = event.timestamp
        let continuesBurst = interaction.lastRoutedScrollTimestamp.map { (0...0.25).contains(timestamp - $0) } ?? false
        let keepRemainder = isPrecise && !startsGesture && continuesBurst
        // Only a strictly horizontal-dominant gesture is unambiguous to the receiving scroll view.
        // For equal axes, deliver the chosen X alone so the receiver cannot choose Y instead.
        let nativeHorizontal = isPrecise && abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
        if horizontalDelta == 0 || nativeHorizontal {
            if !keepRemainder || endsGesture {
                interaction.resetRoutedScroll()
            } else if horizontalDelta != 0 {
                interaction.lastRoutedScrollTimestamp = timestamp
            }
            // A filtered delta must not send its original motion to AppKit. Keep phase markers.
            if horizontalDelta == 0 && (event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0) {
                return horizontalEvent(from: event, points: 0)
            }
            return event
        }

        let remainder = keepRemainder ? interaction.routedScrollRemainder : 0
        let eventDelta = -horizontalDelta + remainder
        let routedDelta = Int64(eventDelta.rounded())
        if isPrecise && !endsGesture {
            interaction.routedScrollRemainder = eventDelta - CGFloat(routedDelta)
            interaction.lastRoutedScrollTimestamp = timestamp
        } else {
            interaction.resetRoutedScroll()
        }
        return horizontalEvent(from: event, points: routedDelta)
    }

    private static func horizontalEvent(from event: NSEvent, points routedDelta: Int64) -> NSEvent? {
        guard routedDelta != 0 || !event.phase.isEmpty || !event.momentumPhase.isEmpty else { return nil }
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

    func loadNewerPageIfNeededPreservingScroll(in scrollView: NSScrollView) {
        let horizontal = vm.layoutMode == .horizontal
        let origin = scrollView.contentView.bounds.origin
        let minimumPrefetch: CGFloat = 320
        let threshold = horizontal ? max(vm.horizontalCardSize + Const.cardSpace * 2, minimumPrefetch) : minimumPrefetch
        guard (horizontal ? origin.x : origin.y) <= threshold,
              !horizontal || isHorizontalScrollPositionSettled(in: scrollView) else { return }
        loadNewerPage()
    }

    /// Puts the page before the list in front of it, and keeps what is in sight where it is.
    func loadNewerPage(followingSelection: Bool = false) {
        guard dataStore.hasNewerDataBeforeCurrentWindow, interaction.previousPageLoadTask == nil,
              let scrollView = interaction.historyScrollView, let document = scrollView.documentView else { return }

        let layout = vm.layoutMode
        let horizontal = layout == .horizontal
        let position = horizontal ? \CGPoint.x : \CGPoint.y
        let extent = horizontal ? \CGSize.width : \CGSize.height
        let oldExtent = document.bounds.size[keyPath: extent]
        let searchSerial = dataStore.searchSerial
        interaction.previousPageLoadTask = Task { @MainActor in
            defer { interaction.previousPageLoadTask = nil }
            guard !Task.isCancelled, await dataStore.loadNewerPageBeforeCurrentWindow() else { return }

            // Keep motion during the fetch. SwiftUI can move the clip itself during layout,
            // so derive the target from its pre-layout position and apply the growth once.
            let oldPosition = scrollView.contentView.bounds.origin[keyPath: position]
            scrollView.window?.contentView?.layoutSubtreeIfNeeded()
            guard !Task.isCancelled, dataStore.searchSerial == searchSerial, vm.layoutMode == layout,
                  interaction.historyScrollView === scrollView, scrollView.documentView === document else { return }

            let newExtent = document.bounds.size[keyPath: extent]
            guard newExtent > oldExtent, !horizontal || isHorizontalScrollPositionSettled(in: scrollView) else { return }
            let clipView = scrollView.contentView
            var origin = clipView.bounds.origin
            let limit = max(0, newExtent - clipView.bounds.size[keyPath: extent])
            origin[keyPath: position] = min(max(0, oldPosition + (newExtent - oldExtent)), limit)
            if followingSelection {
                // Ends the scroll to the selection that is under way. Its target has moved, so it starts anew.
                NSAnimationContext.beginGrouping()
                NSAnimationContext.current.duration = 0
                clipView.animator().setBoundsOrigin(origin)
                NSAnimationContext.endGrouping()
                requestScrollToSelection()
            } else {
                clipView.setBoundsOrigin(origin)
            }
            scrollView.reflectScrolledClipView(clipView)
        }
    }
}
