// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// The horizontal history in AppKit. Cards are placed by hand in a scroll view, and only those in sight,
/// with one more on each side, have a view: a card that scrolls out lends its view to the one that comes in.
///
/// Supports two configurations:
/// - `Configuration`: generic SwiftUI card closures (used by `HistoryStripCheck`).
/// - `ClipboardConfiguration`: pure-AppKit recycled `HorizontalHistoryCardView` pool (`CALayer`/`CATextLayer` + `CardSurfacePool`) with O(1) visible-cell
///   diffing, lazy AppKit `NSMenu`, pooled `IOSurface` rendering, and a scroll-velocity dwell gate.
final class HistoryStripView: NSView {
    struct Configuration {
        /// One entry per place: the survey card, then the items.
        var ids: [AnyHashable]
        var cardSize: CGFloat
        /// Places that are folding away, so the cards after them move up.
        var collapsing: Set<Int>
        /// Places drawn above their neighbours, such as cards with a quick paste number.
        var raised: Set<Int>
        /// The slot of a place, card and spacing after it, padded by `HistoryStripView.margin` for the shadow.
        var card: (Int) -> AnyView
    }

    struct ClipboardConfiguration {
        var showsSurvey: Bool
        var surveyBlurred: Bool
        var surveyFading: Bool
        var surveyCollapsing: Bool
        var onOpenSurvey: () -> Void
        var onHideSurvey: () -> Void

        var items: [ClipboardItem]
        var cardSize: CGFloat
        var selectedID: ClipboardItem.ID?
        var markedOrder: [Int64]
        var quickPasteNumbers: [ClipboardItem.ID: Int]
        var queuePositions: [ClipboardItem.ID: Int]
        var edit: HistoryEdit?
        /// The item that the list opens with.
        var opening: Int?
        /// Whether there are items before those that are loaded.
        var hasNewer = false
        var previewItemID: ClipboardItem.ID?
        /// `uniqueId` of the item that is being dragged. An outline is in the place of its card.
        var draggedID: String?

        var onTap: (ClipboardItem) -> Void
        var onTogglePreview: (ClipboardItem.ID?) -> Void
        var onDelete: (ClipboardItem) -> Void

        var itemOffset: Int { showsSurvey ? 1 : 0 }
        var totalPlaces: Int { items.count + itemOffset }

        func id(at place: Int) -> AnyHashable {
            if showsSurvey && place == 0 { return "survey" }
            let item = items[place - itemOffset]
            return item.id.map(AnyHashable.init) ?? AnyHashable(ObjectIdentifier(item))
        }
    }

    private enum Mode {
        case none
        case generic(Configuration)
        case clipboard(ClipboardConfiguration, ids: [AnyHashable], collapsing: Set<Int>, raised: Set<Int>, markedNumbers: [Int64: Int])
    }

    /// Room around every slot for the card's shadow, inside its view: as much as the slot leaves to it.
    static let margin: CGFloat = 24
    private static let fastScrollVelocityThreshold: CGFloat = 1800
    private static let dwellSettleInterval: TimeInterval = 0.060

    let scrollView: NSScrollView = HistoryStripScrollView()
    private let document = FlippedView()

    // Generic SwiftUI cell pool (HistoryStripCheck + survey card)
    private var cells: [Int: HistoryStripCell] = [:]
    private var spare: [HistoryStripCell] = []

    // Recycled pure-AppKit clipboard card pool (zero SwiftUI NSHostingView per card)
    private var transition: HistoryEditAnimation?
    private var cardCells: [Int: HorizontalHistoryCardView] = [:]
    private var spareCardCells: [HorizontalHistoryCardView] = []
    private var surveyCell: HistoryStripCell?
    private let placeholder = DragPlaceholderView()
    private var minuteListenerID: UUID?
    private var pendingVisibilityDelivery = false
    private var pendingAppearedPlaces: [Int] = []
    private var pendingVisibleRange: ClosedRange<Int>?
    private var lastDeliveredItemCount = 0

    private var mode: Mode = .none
    private var opensList = false
    private var visible: ClosedRange<Int>?

    var currentVisibleRange: ClosedRange<Int>? { visible }
    var currentContentExtent: Double { Double(contentWidth) }
    var currentViewportExtent: Double { Double(scrollView.contentView.bounds.width) }

    // Velocity dwell gate state (single reusable timer avoids 120Hz Mach timer churn)
    private var lastScrollX: CGFloat = 0
    private var lastScrollTime: CFTimeInterval = 0
    private var lastFastScrollTime: CFTimeInterval = 0
    private var dwellTimer: DispatchSourceTimer?
    private var dwellGeneration: UInt64 = 0
    /// How many cards beyond the edges have their pictures ready.
    private static let readAheadCount = 8
    private let pictureReader = CardPictureReader()

    /// Told which places got a view, in the order a lazy stack would make their views appear.
    var onAppear: ((Int) -> Void)?
    /// Told which places are in sight, without the ones kept ready beside them.
    var onVisibleChange: ((ClosedRange<Int>?) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.width, .height]
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.verticalScrollElasticity = .none
        scrollView.contentView.drawsBackground = false
        document.autoresizesSubviews = false
        scrollView.documentView = document
        placeholder.isHidden = true
        placeholder.cornerRadius = Const.radius
        document.addSubview(placeholder)
        // The stack let shadows reach over its edges, into the space above and below it.
        for view in [self, scrollView, scrollView.contentView, document] as [NSView] {
            view.clipsToBounds = false
        }
        addSubview(scrollView)
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView
        )
        minuteListenerID = PanelMinuteClock.shared.addListener { [weak self] in
            guard let self else { return }
            for cell in self.cardCells.values where !cell.isHidden {
                cell.refreshTimestamp()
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
            for cell in cardCells.values { cell.retireToPool() }
            for cell in spareCardCells { cell.retireToPool() }
        }
    }

    override var isFlipped: Bool { true }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            stopScrollingAndCancelTimers()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    func stopScrollingAndCancelTimers() {
        pictureReader.cancel()
        dwellTimer?.cancel()
        dwellTimer = nil
        lastScrollTime = 0
        lastFastScrollTime = 0
        ClipItemThumbnailDecodeGate.shared.endFastScroll()
        ScrollGestureGuard.shared.endScrolling(in: scrollView)
    }

    // MARK: - Active Metrics

    private var activeIDs: [AnyHashable] {
        switch mode {
        case .none: return []
        case .generic(let cfg): return cfg.ids
        case .clipboard(_, let ids, _, _, _): return ids
        }
    }

    private var activeCardSize: CGFloat {
        switch mode {
        case .none: return 0
        case .generic(let cfg): return cfg.cardSize
        case .clipboard(let cfg, _, _, _, _): return cfg.cardSize
        }
    }

    private var activeCollapsing: Set<Int> {
        switch mode {
        case .none: return []
        case .generic(let cfg): return cfg.collapsing
        case .clipboard(_, _, let collapsing, _, _): return collapsing
        }
    }

    private var activeRaised: Set<Int> {
        switch mode {
        case .none: return []
        case .generic(let cfg): return cfg.raised
        case .clipboard(_, _, _, let raised, _): return raised
        }
    }

    private var pitch: CGFloat { activeCardSize + Const.cardSpace }

    /// Where the card of `place` begins, with the places that fold away taken out.
    func minX(of place: Int) -> CGFloat {
        let collapsing = activeCollapsing
        let folded = collapsing.isEmpty ? 0 : collapsing.filter { $0 < place }.count
        return Const.horizontalCardInset + CGFloat(place - folded) * pitch
    }

    private var contentWidth: CGFloat {
        let count = activeIDs.count
        guard count > 0 else { return 0 }
        let shown = count - activeCollapsing.count
        return max(0, Const.horizontalCardInset * 2 + CGFloat(shown) * pitch - Const.cardSpace)
    }

    private func slotWidth(of place: Int) -> CGFloat {
        let count = activeIDs.count
        guard count > 0 else { return 0 }
        return place == count - 1 ? activeCardSize : pitch
    }

    /// Whether the slot of `place`, without its margin, reaches into sight.
    private func isInSight(_ place: Int) -> Bool {
        let bounds = scrollView.contentView.bounds
        let x = minX(of: place)
        return x < bounds.maxX && x + slotWidth(of: place) > bounds.minX
    }

    private func frame(of place: Int) -> NSRect {
        let cardSize = activeCardSize
        guard cardSize > 0 else { return .zero }
        let slotW = slotWidth(of: place)
        let scale = window?.backingScaleFactor ?? 2
        return NSRect(
            x: (minX(of: place) * scale).rounded() / scale - Self.margin,
            y: Const.space4 - Self.margin,
            width: slotW + Self.margin * 2,
            height: cardSize + Self.margin * 2
        )
    }

    private func card(_ place: Int, in configuration: Configuration) -> AnyView {
        AnyView(configuration.card(place).id(configuration.ids[place]))
    }

    override func layout() {
        super.layout()
        document.frame = NSRect(x: 0, y: 0, width: max(contentWidth, scrollView.contentView.bounds.width), height: bounds.height)
        openListIfNeeded()
        refreshVisible()
        placeVisible(animated: false)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    // MARK: - Updates (Generic SwiftUI Mode — HistoryStripCheck)

    func update(_ configuration: Configuration, transaction: Transaction) {
        tearDownClipboardCellsIfNeeded()
        let oldIDs = activeIDs
        let oldCollapsing = activeCollapsing
        mode = .generic(configuration)
        if !oldIDs.isEmpty { followGeneric(from: oldIDs, to: configuration.ids) }

        let width = max(contentWidth, scrollView.contentView.bounds.width)
        let folds = oldCollapsing != configuration.collapsing && transaction.animation != nil && !transaction.disablesAnimations
        withTransaction(transaction) {
            for (place, cell) in cells where place < configuration.ids.count {
                cell.show(card(place, in: configuration))
            }
        }
        applyDocumentWidthAndPlacement(width: width, folds: folds)
        refreshVisible()
    }

    // MARK: - Updates (Recycled Clipboard Card Mode)

    func visibleViews(for ids: Set<Int64>) -> [NSView] {
        cardCells.compactMap { place, cell in
            guard let id = cell.item?.id, ids.contains(id), isInSight(place) else { return nil }
            return cell
        }
    }

    func update(_ configuration: ClipboardConfiguration, transaction: Transaction) {
        tearDownGenericCellsIfNeeded()
        let oldIDs = activeIDs
        let oldCollapsing = activeCollapsing
        var previous: ClipboardConfiguration?
        if case .clipboard(let old, _, _, _, _) = mode { previous = old }
        opensList = opensList || isWhereListOpens
        let edit = configuration.edit?.after(previous?.edit)
        let movement = HistoryEditAnimation(edit, in: scrollView, cells: cardCells) { $0.item?.id }
        if let movement { transition = movement }

        var markedNumbers: [Int64: Int] = [:]
        if !configuration.markedOrder.isEmpty {
            markedNumbers.reserveCapacity(configuration.markedOrder.count)
            for (idx, id) in configuration.markedOrder.enumerated() where markedNumbers[id] == nil {
                markedNumbers[id] = idx + 1
            }
        }

        let offset = configuration.itemOffset
        var ids: [AnyHashable] = []
        ids.reserveCapacity(configuration.totalPlaces)
        var collapsing: Set<Int> = []
        var raised: Set<Int> = []

        if configuration.showsSurvey {
            ids.append("survey")
            if configuration.surveyCollapsing { collapsing.insert(0) }
        }
        for (index, item) in configuration.items.enumerated() {
            let place = index + offset
            ids.append(item.id.map(AnyHashable.init) ?? AnyHashable(ObjectIdentifier(item)))
            if let id = item.id {
                if configuration.quickPasteNumbers[id] != nil || markedNumbers[id] != nil { raised.insert(place) }
            }
        }

        mode = .clipboard(configuration, ids: ids, collapsing: collapsing, raised: raised, markedNumbers: markedNumbers)
        if !oldIDs.isEmpty { followClipboard(from: oldIDs, to: ids) }

        let width = max(contentWidth, scrollView.contentView.bounds.width)
        let folds = oldCollapsing != collapsing && transaction.animation != nil && !transaction.disablesAnimations
        let scale = window?.backingScaleFactor ?? 2

        if configuration.showsSurvey, let surveyCell, surveyCell.isHidden == false {
            withTransaction(transaction) {
                updateSurveyCell(surveyCell, configuration: configuration)
            }
        } else if !configuration.showsSurvey, let surveyCell {
            surveyCell.isHidden = true
            surveyCell.retire()
        }
        for (place, cell) in cardCells {
            let itemIndex = place - offset
            guard configuration.items.indices.contains(itemIndex) else { continue }
            configureCardCell(cell, place: place, itemIndex: itemIndex, configuration: configuration, markedNumbers: markedNumbers, scale: scale)
        }

        applyDocumentWidthAndPlacement(width: width, folds: folds)
        if let focus = edit?.visibleSelection(in: configuration.items).last {
            scroll(toID: focus, anchor: .reveal, animated: false)
            opensList = false
        }
        openListIfNeeded()
        refreshVisible()
        movement?.play(in: scrollView, pitch: pitch, cells: cardCells, id: { $0.item?.id }) { [weak self, weak movement] in
            guard let self, let movement, self.transition === movement else { return }
            self.transition = nil
            self.refreshVisible()
        }
        if let oldDraggedID = previous?.draggedID, oldDraggedID != configuration.draggedID, let cell = cardCells.values.first(where: { $0.currentItemID == oldDraggedID }) {
            DragPlaceholderView.bringBack(cell)
        }
    }

    private func applyDocumentWidthAndPlacement(width: CGFloat, folds: Bool) {
        if folds {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = HorizontalCardRemovalAnimation.widthDuration
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
                document.animator().setFrameSize(NSSize(width: width, height: bounds.height))
                placeVisible(animated: true)
            }
        } else {
            document.setFrameSize(NSSize(width: width, height: bounds.height))
            placeVisible(animated: false)
        }
    }

    private func followGeneric(from oldIDs: [AnyHashable], to newIDs: [AnyHashable]) {
        let stayed = cells.keys.allSatisfy { place in
            place < oldIDs.count && place < newIDs.count && oldIDs[place] == newIDs[place]
        }
        guard !stayed else { return }
        var places: [AnyHashable: Int] = [:]
        places.reserveCapacity(newIDs.count)
        for (place, id) in newIDs.enumerated() where places[id] == nil {
            places[id] = place
        }
        var followed: [Int: HistoryStripCell] = [:]
        for (place, cell) in cells {
            if place < oldIDs.count, let newPlace = places[oldIDs[place]], followed[newPlace] == nil {
                followed[newPlace] = cell
            } else {
                retireGeneric(cell)
            }
        }
        cells = followed
    }

    private func followClipboard(from oldIDs: [AnyHashable], to newIDs: [AnyHashable]) {
        let stayed = cardCells.keys.allSatisfy { place in
            place < oldIDs.count && place < newIDs.count && oldIDs[place] == newIDs[place]
        }
        guard !stayed else { return }
        var places: [AnyHashable: Int] = [:]
        places.reserveCapacity(newIDs.count)
        for (place, id) in newIDs.enumerated() where places[id] == nil {
            places[id] = place
        }
        var followed: [Int: HorizontalHistoryCardView] = [:]
        for (place, cell) in cardCells {
            if place < oldIDs.count, let newPlace = places[oldIDs[place]], followed[newPlace] == nil {
                followed[newPlace] = cell
            } else {
                retireClipboard(cell)
            }
        }
        cardCells = followed
    }

    // MARK: - Scrolling & Velocity Dwell Gate

    @objc private func scrolled() {
        CardTextSurfacePool.shared.noteScrollActivity()
        updateScrollVelocityGate()
        refreshVisible()
    }

    private func updateScrollVelocityGate() {
        guard case .clipboard = mode else { return }
        let now = CACurrentMediaTime()
        let x = scrollView.contentView.bounds.minX
        let dt = now - lastScrollTime
        let dx = abs(x - lastScrollX)
        lastScrollX = x
        lastScrollTime = now

        guard dt > 0.0005 && dt < 0.25 else { return }
        let velocity = dx / CGFloat(dt)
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
        dwellGeneration &+= 1
        let generation = dwellGeneration
        for cell in cardCells.values where !cell.isHidden {
            cell.onDwellSettled(generation)
        }
        readAhead()
    }

    // MARK: - Visible Range Management

    private func refreshVisible() {
        let count = activeIDs.count
        guard count > 0, pitch > 0 else {
            for cell in cells.values { retireGeneric(cell) }
            cells.removeAll()
            for cell in cardCells.values { retireClipboard(cell) }
            cardCells.removeAll()
            surveyCell?.isHidden = true
            surveyCell?.retire()
            placeholder.isHidden = true
            visible = nil
            lastDeliveredItemCount = 0
            return
        }

        let bounds = scrollView.contentView.bounds
        let first = max(0, place(at: bounds.minX - pitch))
        let last = min(count - 1, place(at: bounds.maxX + pitch))
        guard first <= last else { return }

        var appeared: [Int] = []

        switch mode {
        case .none:
            return

        case .generic(let configuration):
            for (place, cell) in cells where place < first || place > last || place >= count {
                retireGeneric(cell)
                cells[place] = nil
            }
            for place in first...last where cells[place] == nil {
                let cell = spare.popLast() ?? makeGenericCell()
                cells[place] = cell
                placeSingleGeneric(place, cell: cell, animated: false)
                cell.isHidden = false
                cell.show(card(place, in: configuration))
                appeared.append(place)
            }
            for (place, cell) in cells {
                let alpha: CGFloat = isInSight(place) ? 1 : 0
                if cell.alphaValue != alpha { cell.alphaValue = alpha }
            }

        case .clipboard(let configuration, _, _, _, let markedNumbers):
            let offset = configuration.itemOffset
            let scale = window?.backingScaleFactor ?? 2

            // Survey card at place 0 (if enabled)
            if configuration.showsSurvey {
                let showSurveyNow = first == 0
                if showSurveyNow {
                    let cell = surveyCell ?? makeSurveyCell()
                    let wasHidden = cell.isHidden
                    placeSingleSurvey(cell, animated: false)
                    cell.isHidden = false
                    if wasHidden {
                        updateSurveyCell(cell, configuration: configuration)
                        appeared.append(0)
                    }
                    let alpha: CGFloat = isInSight(0) ? 1 : 0
                    if cell.alphaValue != alpha { cell.alphaValue = alpha }
                } else if let surveyCell, !surveyCell.isHidden {
                    surveyCell.isHidden = true
                    surveyCell.retire()
                }
            }

            for (place, cell) in cardCells where place < first || place > last || place >= count || (configuration.showsSurvey && place == 0) {
                if transition?.keeps(cell.item?.id) == true { continue }
                retireClipboard(cell)
                cardCells[place] = nil
            }

            let cardStart = max(first, offset)
            if cardStart <= last {
                for place in cardStart...last where cardCells[place] == nil {
                    let itemIndex = place - offset
                    guard configuration.items.indices.contains(itemIndex) else { continue }
                    let cell = spareCardCells.popLast() ?? makeClipboardCell()
                    cardCells[place] = cell
                    placeSingleClipboard(place, cell: cell, animated: false)
                    cell.isHidden = false
                    configureCardCell(cell, place: place, itemIndex: itemIndex, configuration: configuration, markedNumbers: markedNumbers, scale: scale)
                    appeared.append(place)
                }
            }

            let dragged = configuration.draggedID.flatMap { id in cardCells.first { $0.value.currentItemID == id }?.key }
            for (place, cell) in cardCells {
                let visible = isInSight(place) || transition?.keeps(cell.item?.id) == true
                let alpha: CGFloat = visible && place != dragged ? 1 : 0
                if cell.alphaValue != alpha { cell.alphaValue = alpha }
            }
            placeholder.isHidden = dragged == nil
            if let dragged {
                let slot = frame(of: dragged)
                placeholder.frame = NSRect(x: slot.minX + Self.margin, y: slot.minY + Self.margin, width: configuration.cardSize, height: configuration.cardSize)
            }
        }

        // Past either end, as the edges spring back, the nearest card counts as in sight.
        let lower = min(max(0, place(at: bounds.minX)), count - 1)
        let inSight = lower...max(lower, min(count - 1, place(at: bounds.maxX - 1)))
        let changed = inSight != visible
        let itemCountChanged = count != lastDeliveredItemCount
        visible = inSight
        guard HistoryViewportPagingPolicy.shouldDeliverVisibilityUpdate(
            appearedCount: appeared.count,
            visibleRangeChanged: changed,
            itemCountChanged: itemCountChanged,
            contentExtent: Double(contentWidth),
            viewportExtent: Double(bounds.width)
        ) else { return }
        lastDeliveredItemCount = count
        if !appeared.isEmpty {
            pendingAppearedPlaces.append(contentsOf: appeared)
        }
        pendingVisibleRange = inSight
        guard !pendingVisibilityDelivery else { return }
        pendingVisibilityDelivery = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingVisibilityDelivery = false
            let batchAppeared = self.pendingAppearedPlaces
            let batchVisible = self.pendingVisibleRange
            self.pendingAppearedPlaces.removeAll(keepingCapacity: true)
            self.pendingVisibleRange = nil
            if let batchVisible { self.onVisibleChange?(batchVisible) }
            for place in batchAppeared { self.onAppear?(place) }
            self.readAhead()
        }
    }

    /// Reads the pictures of the cards next to those in sight, nearest first.
    private func readAhead() {
        guard case .clipboard(let configuration, _, _, _, _) = mode, let visible, window != nil,
              !ClipItemThumbnailDecodeGate.shared.isScrollingFast else { return }
        let items = configuration.items
        let (first, last) = (visible.lowerBound - configuration.itemOffset, visible.upperBound - configuration.itemOffset)
        let next = (1...Self.readAheadCount).flatMap { [last + $0, first - $0] }
        pictureReader.read(
            // The cards just beyond the edges are there already and read their own.
            next.filter { items.indices.contains($0) && cardCells[$0 + configuration.itemOffset] == nil }.map { items[$0] },
            pixelBounds: HorizontalHistoryCardView.imagePixelBounds(cardSize: configuration.cardSize, scale: window?.backingScaleFactor ?? 2)
        )
    }

    private func place(at x: CGFloat) -> Int {
        var slot = Int(floor((x - Const.horizontalCardInset) / pitch))
        let collapsing = activeCollapsing
        if !collapsing.isEmpty {
            for folded in collapsing.sorted() where folded <= slot {
                slot += 1
            }
        }
        return slot
    }

    private func placeVisible(animated: Bool) {
        switch mode {
        case .none:
            return
        case .generic:
            for (place, cell) in cells {
                placeSingleGeneric(place, cell: cell, animated: animated)
            }
        case .clipboard(let configuration, _, _, _, _):
            if configuration.showsSurvey, let surveyCell, !surveyCell.isHidden {
                placeSingleSurvey(surveyCell, animated: animated)
            }
            for (place, cell) in cardCells {
                placeSingleClipboard(place, cell: cell, animated: animated)
            }
        }
    }

    private func placeSingleGeneric(_ place: Int, cell: HistoryStripCell, animated: Bool) {
        let target = frame(of: place)
        if animated { cell.animator().frame = target } else if cell.frame != target { cell.frame = target }
        cell.cardRect = NSRect(x: Self.margin, y: Self.margin, width: activeCardSize, height: activeCardSize)
        cell.layer?.zPosition = CGFloat(place) + (activeRaised.contains(place) ? 1_000_000 : 0)
    }

    private func placeSingleSurvey(_ cell: HistoryStripCell, animated: Bool) {
        let target = frame(of: 0)
        if animated { cell.animator().frame = target } else if cell.frame != target { cell.frame = target }
        cell.cardRect = NSRect(x: Self.margin, y: Self.margin, width: activeCardSize, height: activeCardSize)
        cell.layer?.zPosition = activeRaised.contains(0) ? 1_000_000 : 0
    }

    private func placeSingleClipboard(_ place: Int, cell: HorizontalHistoryCardView, animated: Bool) {
        let target = frame(of: place)
        if animated { cell.animator().frame = target } else if cell.frame != target { cell.frame = target }
        cell.cardRect = NSRect(x: Self.margin, y: Self.margin, width: activeCardSize, height: activeCardSize)
        cell.layer?.zPosition = CGFloat(place) + (activeRaised.contains(place) ? 1_000_000 : 0)
    }

    private func configureCardCell(
        _ cell: HorizontalHistoryCardView,
        place: Int,
        itemIndex: Int,
        configuration: ClipboardConfiguration,
        markedNumbers: [Int64: Int],
        scale: CGFloat
    ) {
        let item = configuration.items[itemIndex]
        let itemID = item.id
        let selectionNumber = itemID.flatMap { markedNumbers[$0] }
        let isSelected = (configuration.selectedID == itemID && itemID != nil) || selectionNumber != nil
        let quickPaste = itemID.flatMap { configuration.quickPasteNumbers[$0] }
        let queuePos = itemID.flatMap { configuration.queuePositions[$0] }
        let isPreview = itemID != nil && configuration.previewItemID == itemID
        let trailingSpacing: CGFloat = itemIndex == configuration.items.count - 1 ? 0 : Const.cardSpace

        cell.configure(
            item: item,
            cardSize: configuration.cardSize,
            trailingSpacing: trailingSpacing,
            isSelected: isSelected,
            quickPasteNumber: quickPaste,
            queuePosition: queuePos,
            selectionNumber: selectionNumber,
            isPreviewActive: isPreview,
            dwellGeneration: dwellGeneration,
            backingScale: scale,
            onTap: configuration.onTap,
            onTogglePreview: configuration.onTogglePreview,
            onDelete: configuration.onDelete
        )
    }

    private func updateSurveyCell(_ cell: HistoryStripCell, configuration: ClipboardConfiguration) {
        let view = AnyView(
            HorizontalCardRemovalSlot(
                cardWidth: configuration.cardSize,
                trailingSpacing: configuration.items.isEmpty ? 0 : Const.cardSpace,
                isBlurred: configuration.surveyBlurred,
                isFading: configuration.surveyFading,
                isWidthCollapsing: configuration.surveyCollapsing
            ) {
                FeedbackSurveyCardView(
                    cardSize: configuration.cardSize,
                    isHorizontalLayout: true,
                    onOpenSurvey: configuration.onOpenSurvey,
                    onHide: configuration.onHideSurvey
                )
            }
            .padding(Self.margin)
        )
        cell.show(view)
    }

    private func makeGenericCell() -> HistoryStripCell {
        let cell = HistoryStripCell()
        document.addSubview(cell)
        return cell
    }

    private func makeSurveyCell() -> HistoryStripCell {
        let cell = HistoryStripCell()
        cell.isHidden = true
        document.addSubview(cell)
        surveyCell = cell
        return cell
    }

    private func makeClipboardCell() -> HorizontalHistoryCardView {
        let cell = HorizontalHistoryCardView(frame: .zero)
        cell.translatesAutoresizingMaskIntoConstraints = false
        cell.autoresizesSubviews = false
        document.addSubview(cell)
        return cell
    }

    private func retireGeneric(_ cell: HistoryStripCell) {
        cell.isHidden = true
        cell.retire()
        spare.append(cell)
    }

    private func retireClipboard(_ cell: HorizontalHistoryCardView) {
        cell.isHidden = true
        cell.retireToPool()
        spareCardCells.append(cell)
    }

    private func tearDownGenericCellsIfNeeded() {
        guard !cells.isEmpty || !spare.isEmpty else { return }
        for cell in cells.values {
            cell.retire()
            cell.removeFromSuperview()
        }
        for cell in spare {
            cell.retire()
            cell.removeFromSuperview()
        }
        cells.removeAll()
        spare.removeAll()
    }

    private func tearDownClipboardCellsIfNeeded() {
        guard !cardCells.isEmpty || !spareCardCells.isEmpty || surveyCell != nil else { return }
        for cell in cardCells.values {
            cell.retireToPool()
            cell.removeFromSuperview()
        }
        for cell in spareCardCells {
            cell.retireToPool()
            cell.removeFromSuperview()
        }
        cardCells.removeAll()
        spareCardCells.removeAll()
        surveyCell?.retire()
        surveyCell?.removeFromSuperview()
        surveyCell = nil
    }

    // MARK: - Scrolling to a card

    enum Anchor {
        case leading, center, trailing, reveal, opening
    }

    /// Whether nobody has scrolled the list since it opened. It then stays there when its items are replaced.
    private var isWhereListOpens: Bool {
        guard case .clipboard(let configuration, _, _, _, _) = mode, let opening = configuration.opening else { return true }
        return abs(origin(of: opening + configuration.itemOffset, anchor: .opening).x - scrollView.contentView.bounds.minX) < 1
    }

    /// The list is where it opens before it is first seen.
    private func openListIfNeeded() {
        guard opensList, scrollView.contentView.bounds.width > 0,
              case .clipboard(let configuration, _, _, _, _) = mode, let opening = configuration.opening else { return }
        opensList = false
        scroll(to: opening + configuration.itemOffset, anchor: .opening, animated: false)
    }

    /// Brings the card of `id` into sight, wherever it is when this runs.
    func scroll(toID id: AnyHashable, anchor: Anchor, animated: Bool) {
        guard let place = activeIDs.firstIndex(of: id) else { return }
        scroll(to: place, anchor: anchor, animated: animated)
    }

    /// Brings `place` into sight the way `ScrollViewProxy.scrollTo` places a slot of a lazy stack.
    func scroll(to place: Int, anchor: Anchor, animated: Bool) {
        guard activeIDs.indices.contains(place) else { return }
        let clip = scrollView.contentView
        let origin = origin(of: place, anchor: anchor)
        guard abs(origin.x - clip.bounds.minX) > 0.25 else { return }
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

    private func origin(of place: Int, anchor: Anchor) -> NSPoint {
        let clip = scrollView.contentView
        let width = clip.bounds.width
        let slotW = slotWidth(of: place)
        let x = minX(of: place)
        let target: CGFloat = switch anchor {
        case .leading: x
        case .center: x + slotW / 2 - width / 2
        case .trailing: x + slotW - width
        case .reveal:
            HistoryViewportPagingPolicy.origin(
                revealing: (x - Const.horizontalCardInset)...(x + activeCardSize + Const.horizontalCardInset),
                in: clip.bounds.minX...clip.bounds.maxX
            )
        case .opening:
            if case .clipboard(let configuration, _, _, _, _) = mode {
                HistoryViewportPagingPolicy.origin(
                    openingAt: (x - Const.horizontalCardInset)...(x + activeCardSize + Const.horizontalCardInset),
                    in: width, of: document.frame.width, hasNewer: configuration.hasNewer
                )
            } else {
                0
            }
        }
        return NSPoint(x: min(max(0, target), max(0, document.frame.width - width)), y: clip.bounds.minY)
    }
}

/// A document view that counts from the top.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
