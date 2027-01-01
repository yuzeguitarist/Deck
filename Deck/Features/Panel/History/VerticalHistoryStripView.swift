// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Pure AppKit recycled vertical history strip replacing SwiftUI `LazyVStack`.
///
/// Maintains a fixed pool of visible + 4 `VerticalHistoryRowView` instances (~18 total),
/// providing O(1) memory across arbitrary list lengths, O(1) selection updates, and a
/// scroll-velocity dwell gate for thumbnail decodes.
final class VerticalHistoryStripView: NSView {
    struct Configuration {
        var items: [ClipboardItem]
        var isCompact: Bool
        var topInset: CGFloat
        var bottomInset: CGFloat
        var selectedID: ClipboardItem.ID?
        var markedOrder: [Int64]
        var quickPasteNumbers: [ClipboardItem.ID: Int]
        var queuePositions: [ClipboardItem.ID: Int]
        var edit: HistoryEdit?
        /// The item that the list opens with.
        var opening: Int?
        /// Whether there are items before those that are loaded.
        var hasNewer = false
        /// `uniqueId` of the item that is being dragged. An outline is in the place of its row.
        var draggedID: String?
        var showsSurvey: Bool
        var surveyCardSize: CGFloat
        var onOpenSurvey: () -> Void
        var onHideSurvey: () -> Void
        var onTap: (ClipboardItem) -> Void
        var onTogglePreview: (ClipboardItem.ID?) -> Void
        var onDelete: (ClipboardItem) -> Void
    }

    private static let fastScrollVelocityThreshold: CGFloat = 1800
    private static let dwellSettleInterval: TimeInterval = 0.060
    private static let surveyEstimatedHeight: CGFloat = 112

    let scrollView: NSScrollView = HistoryStripScrollView()
    private let document = VerticalFlippedDocumentView()
    private var transition: HistoryEditAnimation?
    private var rows: [Int: VerticalHistoryRowView] = [:]
    private var spareRows: [VerticalHistoryRowView] = []
    private var surveyHost: NSHostingView<AnyView>?
    private let placeholder = DragPlaceholderView()

    private var configuration: Configuration?
    private var opensList = false
    private var markedNumbers: [Int64: Int] = [:]
    private var visibleRange: ClosedRange<Int>?
    private var minuteListenerID: UUID?

    private var lastScrollY: CGFloat = 0
    private var lastScrollTime: CFTimeInterval = 0
    private var lastFastScrollTime: CFTimeInterval = 0
    private var dwellTimer: DispatchSourceTimer?
    private var pendingVisibilityDelivery = false
    private var pendingAppearedIndices: [Int] = []
    private var pendingVisibleRange: ClosedRange<Int>?
    private var lastDeliveredItemCount = 0
    private var hoverTrackingArea: NSTrackingArea?
    private var hoveredRowIndex: Int?

    var onAppear: ((Int) -> Void)?
    var onVisibleChange: ((ClosedRange<Int>?) -> Void)?

    var currentVisibleRange: ClosedRange<Int>? { visibleRange }
    var currentContentExtent: Double { Double(contentHeight) }
    var currentViewportExtent: Double { Double(scrollView.contentView.bounds.height) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        scrollView.wantsLayer = true
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.verticalScrollElasticity = .allowed
        scrollView.contentView.drawsBackground = false
        document.autoresizesSubviews = false
        scrollView.documentView = document
        placeholder.isHidden = true
        document.addSubview(placeholder)
        addSubview(scrollView)

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView
        )

        minuteListenerID = PanelMinuteClock.shared.addListener { [weak self] in
            guard let self else { return }
            for row in self.rows.values where !row.isHidden {
                row.refreshTimestamp()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    deinit {
        MainActor.assumeIsolated {
            dwellTimer?.cancel()
            dwellTimer = nil
            if let id = minuteListenerID {
                PanelMinuteClock.shared.removeListener(id)
                minuteListenerID = nil
            }
            for row in rows.values { row.retireToPool() }
            for row in spareRows { row.retireToPool() }
        }
    }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard pitch > 0, !rows.isEmpty else {
            clearHoveredRow()
            return
        }
        let docPoint = document.convert(event.locationInWindow, from: nil)
        let idx = Int(floor((docPoint.y - itemsOriginY) / pitch))
        if let row = rows[idx], !row.isHidden, row.frame.contains(docPoint) {
            if hoveredRowIndex != idx {
                if let old = hoveredRowIndex { rows[old]?.setHovered(false) }
                hoveredRowIndex = idx
                row.setHovered(true)
            }
        } else {
            clearHoveredRow()
        }
    }

    override func mouseExited(with event: NSEvent) {
        clearHoveredRow()
    }

    private func clearHoveredRow() {
        guard let old = hoveredRowIndex else { return }
        hoveredRowIndex = nil
        rows[old]?.setHovered(false)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            stopScrollingAndCancelTimers()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    func stopScrollingAndCancelTimers() {
        dwellTimer?.cancel()
        dwellTimer = nil
        lastScrollTime = 0
        lastFastScrollTime = 0
        ClipItemThumbnailDecodeGate.shared.endFastScroll()
        ScrollGestureGuard.shared.endScrolling(in: scrollView)
    }

    // MARK: - Geometry

    private var rowHeight: CGFloat {
        (configuration?.isCompact ?? false) ? Const.verticalCompactRowHeight : Const.verticalRowHeight
    }

    private var rowSpacing: CGFloat {
        (configuration?.isCompact ?? false) ? Const.verticalCompactRowSpace : Const.verticalRowSpace
    }

    private var pitch: CGFloat { rowHeight + rowSpacing }

    private var surveySectionHeight: CGFloat {
        guard configuration?.showsSurvey == true else { return 0 }
        return Self.surveyEstimatedHeight + rowSpacing
    }

    private var edgeSpacing: CGFloat { Const.space4 + rowSpacing }

    private var itemsOriginY: CGFloat {
        guard let configuration else { return 0 }
        return edgeSpacing + configuration.topInset + surveySectionHeight
    }

    private var contentHeight: CGFloat {
        guard let configuration else { return 0 }
        let itemsHeight = configuration.items.isEmpty
            ? 0
            : CGFloat(configuration.items.count) * pitch - rowSpacing
        return itemsOriginY + itemsHeight + edgeSpacing + configuration.bottomInset
    }

    private func frame(forIndex index: Int) -> NSRect {
        let width = max(40, bounds.width - Const.space8 * 2)
        return NSRect(
            x: Const.space8,
            y: itemsOriginY + CGFloat(index) * pitch,
            width: width,
            height: rowHeight
        )
    }

    override func layout() {
        super.layout()
        let width = max(bounds.width, scrollView.contentView.bounds.width)
        let height = max(contentHeight, scrollView.contentView.bounds.height)
        if document.frame.size != NSSize(width: width, height: height) {
            document.frame = NSRect(x: 0, y: 0, width: width, height: height)
        }
        layoutSurveyIfNeeded()
        openListIfNeeded()
        refreshVisible()
        for (idx, row) in rows {
            let target = frame(forIndex: idx)
            if row.frame != target { row.frame = target }
        }
    }

    // MARK: - Updates

    func visibleViews(for ids: Set<Int64>) -> [NSView] {
        rows.values.compactMap { row in
            guard let id = row.currentItem?.id, ids.contains(id), row.frame.intersects(scrollView.contentView.bounds) else { return nil }
            return row
        }
    }

    func update(_ configuration: Configuration) {
        let edit = configuration.edit?.after(self.configuration?.edit)
        let movement = HistoryEditAnimation(edit, in: scrollView, cells: rows) { $0.currentItem?.id }
        if let movement { transition = movement }
        let oldItems = self.configuration?.items ?? []
        opensList = opensList || isWhereListOpens
        let oldCompact = self.configuration?.isCompact
        let oldDraggedID = self.configuration?.draggedID
        self.configuration = configuration

        markedNumbers.removeAll(keepingCapacity: true)
        for (idx, id) in configuration.markedOrder.enumerated() where markedNumbers[id] == nil {
            markedNumbers[id] = idx + 1
        }

        if !oldItems.isEmpty {
            follow(from: oldItems, to: configuration.items)
        }

        updateSurveyHost(configuration: configuration)
        ScrollEnds(
            top: .init(blur: configuration.topInset + ProgressiveBlurView.way, blurBeyondRest: ProgressiveBlurView.way),
            // All of the blur only from the middle of the buttons on, so that it begins below the last whole row.
            bottom: .init(blur: configuration.bottomInset / 2 + ProgressiveBlurView.way, blurBeyondRest: ProgressiveBlurView.way),
            fades: true
        ).apply(to: scrollView)

        let width = max(bounds.width, scrollView.contentView.bounds.width)
        let height = max(contentHeight, scrollView.contentView.bounds.height)
        document.frame = NSRect(x: 0, y: 0, width: width, height: height)

        let allowAsync = !ClipItemThumbnailDecodeGate.shared.isScrollingFast
        for (index, row) in rows where configuration.items.indices.contains(index) {
            if oldCompact != configuration.isCompact {
                row.frame = frame(forIndex: index)
            }
            configureRow(row, at: index, configuration: configuration, allowAsyncLoad: allowAsync)
        }

        if let focus = edit?.visibleSelection(in: configuration.items).last {
            scroll(toID: focus, anchor: .reveal, animated: false)
            opensList = false
        }
        openListIfNeeded()
        refreshVisible()
        movement?.play(in: scrollView, pitch: pitch, cells: rows, id: { $0.currentItem?.id }) { [weak self, weak movement] in
            guard let self, let movement, self.transition === movement else { return }
            self.transition = nil
            self.refreshVisible()
        }
        if let oldDraggedID, oldDraggedID != configuration.draggedID, let row = rows.values.first(where: { $0.currentItem?.uniqueId == oldDraggedID }) {
            DragPlaceholderView.bringBack(row)
        }
    }

    private func follow(from oldItems: [ClipboardItem], to newItems: [ClipboardItem]) {
        let stayed = rows.keys.allSatisfy { idx in
            idx < oldItems.count && idx < newItems.count && oldItems[idx].uniqueId == newItems[idx].uniqueId
        }
        guard !stayed else { return }

        var indexByID: [String: Int] = [:]
        indexByID.reserveCapacity(newItems.count)
        for (idx, item) in newItems.enumerated() where indexByID[item.uniqueId] == nil {
            indexByID[item.uniqueId] = idx
        }

        var followed: [Int: VerticalHistoryRowView] = [:]
        for (idx, row) in rows {
            if idx < oldItems.count, let newIdx = indexByID[oldItems[idx].uniqueId], followed[newIdx] == nil {
                followed[newIdx] = row
                row.frame = frame(forIndex: newIdx)
            } else {
                retire(row)
            }
        }
        rows = followed
    }

    // MARK: - Scrolling & Velocity Dwell Gate

    @objc private func scrolled() {
        CardTextSurfacePool.shared.noteScrollActivity()
        clearHoveredRow()
        updateScrollVelocityGate()
        refreshVisible()
    }

    private func updateScrollVelocityGate() {
        let now = CACurrentMediaTime()
        let y = scrollView.contentView.bounds.minY
        let dt = now - lastScrollTime
        let dy = abs(y - lastScrollY)
        lastScrollY = y
        lastScrollTime = now

        guard dt > 0.0005 && dt < 0.25 else { return }
        let velocity = dy / CGFloat(dt)
        if velocity >= Self.fastScrollVelocityThreshold {
            lastFastScrollTime = now
            ClipItemThumbnailDecodeGate.shared.beginFastScroll()
            armDwellTimerIfNeeded()
        } else if dwellTimer != nil {
            lastFastScrollTime = now
        }
    }

    private func armDwellTimerIfNeeded() {
        guard dwellTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.dwellSettleInterval, repeating: .never, leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in
            self?.handleDwellTimerFired()
        }
        dwellTimer = timer
        timer.resume()
    }

    private func handleDwellTimerFired() {
        let elapsed = CACurrentMediaTime() - lastFastScrollTime
        if elapsed < Self.dwellSettleInterval - 0.005 {
            let remaining = max(0.015, Self.dwellSettleInterval - elapsed)
            dwellTimer?.schedule(deadline: .now() + remaining, repeating: .never, leeway: .milliseconds(5))
            return
        }
        dwellTimer?.cancel()
        dwellTimer = nil
        ClipItemThumbnailDecodeGate.shared.endFastScroll()
        for row in rows.values where !row.isHidden {
            row.triggerDwellLoadIfNeeded()
        }
    }

    // MARK: - Visible Recycling

    private func refreshVisible() {
        guard let configuration, !configuration.items.isEmpty, pitch > 0 else {
            for row in rows.values { retire(row) }
            rows.removeAll()
            placeholder.isHidden = true
            visibleRange = nil
            lastDeliveredItemCount = 0
            return
        }

        let clipBounds = scrollView.contentView.bounds
        let count = configuration.items.count
        let originY = itemsOriginY
        let first = max(0, Int(floor((clipBounds.minY - originY) / pitch)) - 1)
        let last = min(count - 1, Int(floor((clipBounds.maxY - originY) / pitch)) + 1)
        guard first <= last else { return }

        for (idx, row) in rows where idx < first || idx > last || idx >= count {
            if transition?.keeps(row.currentItem?.id) == true { continue }
            if hoveredRowIndex == idx { hoveredRowIndex = nil }
            retire(row)
            rows[idx] = nil
        }

        var appeared: [Int] = []
        let allowAsync = !ClipItemThumbnailDecodeGate.shared.isScrollingFast

        for idx in first...last where rows[idx] == nil {
            let row = spareRows.popLast() ?? makeRow()
            rows[idx] = row
            let targetFrame = frame(forIndex: idx)
            if row.frame != targetFrame { row.frame = targetFrame }
            row.isHidden = false
            configureRow(row, at: idx, configuration: configuration, allowAsyncLoad: allowAsync)
            appeared.append(idx)
        }

        let dragged = configuration.draggedID.flatMap { id in rows.first { $0.value.currentItem?.uniqueId == id }?.key }
        for (idx, row) in rows {
            let alpha: CGFloat = idx == dragged ? 0 : 1
            if row.alphaValue != alpha { row.alphaValue = alpha }
        }
        placeholder.isHidden = dragged == nil
        if let dragged {
            placeholder.cornerRadius = VerticalHistoryRowView.cornerRadius(isCompact: configuration.isCompact)
            placeholder.frame = frame(forIndex: dragged)
        }

        let visLower = min(max(0, Int(floor((clipBounds.minY - originY) / pitch))), count - 1)
        let visUpper = max(visLower, min(count - 1, Int(floor((clipBounds.maxY - 1 - originY) / pitch))))
        let inSight = visLower...visUpper
        let changed = inSight != visibleRange
        let itemCountChanged = count != lastDeliveredItemCount
        visibleRange = inSight

        guard HistoryViewportPagingPolicy.shouldDeliverVisibilityUpdate(
            appearedCount: appeared.count,
            visibleRangeChanged: changed,
            itemCountChanged: itemCountChanged,
            contentExtent: Double(contentHeight),
            viewportExtent: Double(clipBounds.height)
        ) else { return }
        lastDeliveredItemCount = count
        if !appeared.isEmpty {
            pendingAppearedIndices.append(contentsOf: appeared)
        }
        pendingVisibleRange = inSight
        guard !pendingVisibilityDelivery else { return }
        pendingVisibilityDelivery = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingVisibilityDelivery = false
            let batchAppeared = self.pendingAppearedIndices
            let batchVisible = self.pendingVisibleRange
            self.pendingAppearedIndices.removeAll(keepingCapacity: true)
            self.pendingVisibleRange = nil
            if let batchVisible { self.onVisibleChange?(batchVisible) }
            for idx in batchAppeared { self.onAppear?(idx) }
        }
    }

    private func configureRow(
        _ row: VerticalHistoryRowView,
        at index: Int,
        configuration: Configuration,
        allowAsyncLoad: Bool
    ) {
        let item = configuration.items[index]
        let itemID = item.id
        let selectionNumber = itemID.flatMap { markedNumbers[$0] }
        let isSelected = (configuration.selectedID == itemID && itemID != nil) || selectionNumber != nil
        let quickPaste = itemID.flatMap { configuration.quickPasteNumbers[$0] }
        let queuePos = itemID.flatMap { configuration.queuePositions[$0] }

        row.onTap = configuration.onTap
        row.onTogglePreview = configuration.onTogglePreview
        row.onDelete = configuration.onDelete
        row.configure(
            item: item,
            isCompact: configuration.isCompact,
            isSelected: isSelected,
            quickPasteNumber: quickPaste,
            selectionNumber: selectionNumber,
            queuePosition: queuePos,
            allowAsyncLoad: allowAsyncLoad
        )
    }

    private func makeRow() -> VerticalHistoryRowView {
        let row = VerticalHistoryRowView(frame: .zero)
        document.addSubview(row)
        return row
    }

    private func retire(_ row: VerticalHistoryRowView) {
        row.isHidden = true
        row.retireToPool()
        if spareRows.count < 4 {
            spareRows.append(row)
        } else {
            row.removeFromSuperview()
        }
    }

    private func updateSurveyHost(configuration: Configuration) {
        if configuration.showsSurvey {
            let root = AnyView(
                FeedbackSurveyCardView(
                    cardSize: configuration.surveyCardSize,
                    isHorizontalLayout: false,
                    onOpenSurvey: configuration.onOpenSurvey,
                    onHide: configuration.onHideSurvey
                )
            )
            if let host = surveyHost {
                host.rootView = root
                host.isHidden = false
            } else {
                let host = NSHostingView(rootView: root)
                host.wantsLayer = true
                host.layer?.contentsFormat = .RGBA8Uint
                host.layer?.drawsAsynchronously = false
                document.addSubview(host)
                surveyHost = host
            }
            layoutSurveyIfNeeded()
        } else if let host = surveyHost {
            host.removeFromSuperview()
            surveyHost = nil
        }
    }

    private func layoutSurveyIfNeeded() {
        guard let configuration, configuration.showsSurvey, let host = surveyHost else { return }
        let width = max(40, bounds.width - Const.space8 * 2)
        host.frame = NSRect(
            x: Const.space8,
            y: edgeSpacing + configuration.topInset,
            width: width,
            height: Self.surveyEstimatedHeight
        )
    }

    // MARK: - Scrolling to an Item

    enum Anchor {
        case top, center, bottom, reveal, opening
    }

    /// Whether nobody has scrolled the list since it opened. It then stays there when its items are replaced.
    private var isWhereListOpens: Bool {
        guard let opening = configuration?.opening else { return true }
        return abs(originY(of: opening, anchor: .opening) - scrollView.contentView.bounds.minY) < 1
    }

    /// The list is where it opens before it is first seen.
    private func openListIfNeeded() {
        guard opensList, scrollView.contentView.bounds.height > 0, let opening = configuration?.opening else { return }
        opensList = false
        scroll(toY: originY(of: opening, anchor: .opening), animated: false)
    }

    func scrollToTop(animated: Bool) {
        scroll(toY: 0, animated: animated)
    }

    func scroll(toID id: ClipboardItem.ID, anchor: Anchor, animated: Bool) {
        guard let configuration,
              let index = configuration.items.firstIndex(where: { $0.id == id }) else { return }
        if index == 0, anchor == .top {
            scrollToTop(animated: animated)
            return
        }
        scroll(toY: originY(of: index, anchor: anchor), animated: animated)
    }

    private func originY(of index: Int, anchor: Anchor) -> CGFloat {
        guard let configuration else { return 0 }
        let clip = scrollView.contentView
        let viewHeight = clip.bounds.height
        let rowRect = frame(forIndex: index)
        let shown = (rowRect.minY - configuration.topInset - edgeSpacing)...(rowRect.maxY + configuration.bottomInset + edgeSpacing)
        let targetY: CGFloat = switch anchor {
        case .top: rowRect.minY - configuration.topInset
        case .center: rowRect.midY - viewHeight * 0.5
        case .bottom: rowRect.maxY - viewHeight * 0.74
        case .reveal: HistoryViewportPagingPolicy.origin(revealing: shown, in: clip.bounds.minY...clip.bounds.maxY)
        case .opening: HistoryViewportPagingPolicy.origin(openingAt: shown, in: viewHeight, of: document.frame.height, hasNewer: configuration.hasNewer)
        }
        return min(max(0, targetY), max(0, document.frame.height - viewHeight))
    }

    private func scroll(toY targetY: CGFloat, animated: Bool) {
        let clip = scrollView.contentView
        let origin = NSPoint(x: clip.bounds.minX, y: targetY)
        guard abs(origin.y - clip.bounds.minY) > 0.25 else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                clip.animator().setBoundsOrigin(origin)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.scrollView.reflectScrolledClipView(clip) }
            }
        } else {
            clip.setBoundsOrigin(origin)
            scrollView.reflectScrolledClipView(clip)
        }
    }
}

private final class VerticalFlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}
