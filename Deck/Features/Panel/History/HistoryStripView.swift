// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// The horizontal history in AppKit. Cards are placed by hand in a scroll view, and only those in sight,
/// with one more on each side, have a view: a card that scrolls out lends its view to the one that comes in.
/// The one more on each side stays transparent until its slot comes into sight, as a lazy stack shows it;
/// a hidden view would cost a new rendering each time it is shown.
/// Scrolling moves layers and asks SwiftUI for nothing, while every card is still the SwiftUI view it was.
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

    /// Room around every slot for the card's shadow, inside its view: as much as the slot leaves to it.
    static let margin: CGFloat = 24
    let scrollView: NSScrollView = HistoryStripScrollView()
    private let document = FlippedView()
    private var cells: [Int: HistoryStripCell] = [:]
    private var spare: [HistoryStripCell] = []
    private var configuration: Configuration?
    private var visible: ClosedRange<Int>?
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
        scrollView.documentView = document
        // The stack let shadows reach over its edges, into the space above and below it.
        for view in [self, scrollView, scrollView.contentView, document] as [NSView] {
            view.clipsToBounds = false
        }
        addSubview(scrollView)
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override var isFlipped: Bool { true }

    // MARK: - Geometry

    private var pitch: CGFloat { (configuration?.cardSize ?? 0) + Const.cardSpace }

    /// Where the card of `place` begins, with the places that fold away taken out.
    func minX(of place: Int) -> CGFloat {
        guard let configuration else { return 0 }
        let folded = configuration.collapsing.filter { $0 < place }.count
        return Const.cardSpace + CGFloat(place - folded) * pitch
    }

    private var contentWidth: CGFloat {
        guard let configuration, !configuration.ids.isEmpty else { return 0 }
        let shown = configuration.ids.count - configuration.collapsing.count
        // The last place has no spacing after it, like the stack's last slot.
        return max(0, Const.cardSpace * 2 + CGFloat(shown) * pitch - Const.cardSpace)
    }

    private func slotWidth(of place: Int) -> CGFloat {
        guard let configuration else { return 0 }
        return place == configuration.ids.count - 1 ? configuration.cardSize : pitch
    }

    /// Whether the slot of `place`, without its margin, reaches into sight.
    private func isInSight(_ place: Int) -> Bool {
        let bounds = scrollView.contentView.bounds
        let minX = minX(of: place)
        return minX < bounds.maxX && minX + slotWidth(of: place) > bounds.minX
    }

    /// The slot of `place` with its margin: the card, the spacing after it unless it is the last. It
    /// begins on a pixel of the screen, so that a card size between pixels does not leave the cards
    /// after the first between pixels, drawn soft.
    private func frame(of place: Int) -> NSRect {
        guard let configuration else { return .zero }
        let slotWidth = slotWidth(of: place)
        let scale = window?.backingScaleFactor ?? 2
        return NSRect(
            x: (minX(of: place) * scale).rounded() / scale - Self.margin, y: Const.space4 - Self.margin,
            width: slotWidth + Self.margin * 2, height: configuration.cardSize + Self.margin * 2
        )
    }

    /// The card of `place` with the identity of its item, as `ForEach` gives it: a view that comes to show
    /// another item starts afresh and does not keep the state of the card it showed before.
    private func card(_ place: Int, in configuration: Configuration) -> AnyView {
        AnyView(configuration.card(place).id(configuration.ids[place]))
    }

    override func layout() {
        super.layout()
        document.frame = NSRect(x: 0, y: 0, width: max(contentWidth, scrollView.contentView.bounds.width), height: bounds.height)
        refreshVisible()
        place(Array(cells.keys), animated: false)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    // MARK: - Updates

    /// Takes the newest state of the list. Every card in sight is given its newest view, inside
    /// `transaction`, so that SwiftUI animates what it animates in the list.
    func update(_ configuration: Configuration, transaction: Transaction) {
        let old = self.configuration
        self.configuration = configuration
        if let old { follow(from: old.ids, to: configuration.ids) }
        let width = max(contentWidth, scrollView.contentView.bounds.width)
        let folds = old?.collapsing != configuration.collapsing && transaction.animation != nil && !transaction.disablesAnimations
        withTransaction(transaction) {
            for (place, cell) in cells where place < configuration.ids.count {
                cell.show(card(place, in: configuration))
            }
        }
        if folds {
            // The cards after a card that folds away move up as its slot narrows, on the curve of the stack.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = HorizontalCardRemovalAnimation.widthDuration
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0, 0, 1)
                document.animator().setFrameSize(NSSize(width: width, height: bounds.height))
                place(Array(cells.keys), animated: true)
            }
        } else {
            document.setFrameSize(NSSize(width: width, height: bounds.height))
            place(Array(cells.keys), animated: false)
        }
        refreshVisible()
    }

    /// Moves every view to the place its item has now, as `ForEach` keeps a view with its item. A view
    /// whose item is gone lets go of it.
    private func follow(from oldIDs: [AnyHashable], to newIDs: [AnyHashable]) {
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
                retire(cell)
            }
        }
        cells = followed
    }

    @objc private func scrolled() {
        refreshVisible()
    }

    /// Gives a view to each place in sight and takes it from places that left.
    private func refreshVisible() {
        guard let configuration, !configuration.ids.isEmpty, pitch > 0 else {
            for cell in cells.values { retire(cell) }
            cells.removeAll()
            visible = nil
            return
        }
        let bounds = scrollView.contentView.bounds
        let first = max(0, place(at: bounds.minX - pitch))
        let last = min(configuration.ids.count - 1, place(at: bounds.maxX + pitch))
        guard first <= last else { return }
        for (place, cell) in cells where place < first || place > last || place >= configuration.ids.count {
            retire(cell)
            cells[place] = nil
        }
        var appeared: [Int] = []
        for place in first...last where cells[place] == nil {
            let cell = spare.popLast() ?? makeCell()
            cells[place] = cell
            self.place([place], animated: false)
            cell.isHidden = false
            cell.show(card(place, in: configuration))
            appeared.append(place)
        }
        for (place, cell) in cells {
            let alpha: CGFloat = isInSight(place) ? 1 : 0
            if cell.alphaValue != alpha { cell.alphaValue = alpha }
        }
        // Past either end, as the edges spring back, the nearest card counts as in sight.
        let lower = min(max(0, place(at: bounds.minX)), configuration.ids.count - 1)
        let inSight = lower...max(lower, min(configuration.ids.count - 1, place(at: bounds.maxX - 1)))
        // After the update that is under way, as a lazy stack calls onAppear.
        let changed = inSight != visible
        visible = inSight
        guard !appeared.isEmpty || changed else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            appeared.forEach { self.onAppear?($0) }
            if changed { self.onVisibleChange?(inSight) }
        }
    }

    /// The place whose slot holds `x`, counted without the places that fold away.
    private func place(at x: CGFloat) -> Int {
        guard let configuration else { return 0 }
        var slot = Int(floor((x - Const.cardSpace) / pitch))
        // Each place that folds away before this one moves the rest up by one.
        for folded in configuration.collapsing.sorted() where folded <= slot {
            slot += 1
        }
        return slot
    }

    private func place(_ places: [Int], animated: Bool) {
        guard let configuration else { return }
        for place in places {
            guard let cell = cells[place] else { continue }
            let target = frame(of: place)
            if animated { cell.animator().frame = target } else { cell.frame = target }
            cell.cardRect = NSRect(x: Self.margin, y: Self.margin, width: configuration.cardSize, height: configuration.cardSize)
            // Later cards lie over earlier ones, as in a stack; a raised one over all of them.
            cell.layer?.zPosition = CGFloat(place) + (configuration.raised.contains(place) ? 1_000_000 : 0)
        }
    }

    private func makeCell() -> HistoryStripCell {
        let cell = HistoryStripCell()
        document.addSubview(cell)
        return cell
    }

    private func retire(_ cell: HistoryStripCell) {
        cell.isHidden = true
        cell.retire()
        spare.append(cell)
    }

    // MARK: - Scrolling to a card

    enum Anchor {
        case leading, center, trailing
    }

    /// Brings the card of `id` into sight, wherever it is when this runs.
    func scroll(toID id: AnyHashable, anchor: Anchor, animated: Bool) {
        guard let place = configuration?.ids.firstIndex(of: id) else { return }
        scroll(to: place, anchor: anchor, animated: animated)
    }

    /// Brings `place` into sight the way `ScrollViewProxy.scrollTo` places a slot of a lazy stack.
    func scroll(to place: Int, anchor: Anchor, animated: Bool) {
        guard let configuration, configuration.ids.indices.contains(place) else { return }
        let clip = scrollView.contentView
        let width = clip.bounds.width
        let slotWidth = slotWidth(of: place)
        let minX = minX(of: place)
        let target: CGFloat = switch anchor {
        case .leading: minX
        case .center: minX + slotWidth / 2 - width / 2
        case .trailing: minX + slotWidth - width
        }
        let origin = NSPoint(x: min(max(0, target), max(0, document.frame.width - width)), y: clip.bounds.minY)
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
}

/// A document view that counts from the top.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// Keeps trackpad and Magic Mouse scroll events on the app's event dispatch path so `HistoryListView`'s
/// local `.scrollWheel` monitor can route every vertical event of a gesture horizontally. Plain
/// `NSScrollView` enables responsive scrolling, which consumes events after `.began` internally and
/// bypasses `NSEvent.addLocalMonitorForEvents`.
private final class HistoryStripScrollView: NSScrollView {
    override class var isCompatibleWithResponsiveScrolling: Bool { false }
}
