// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// One local edit, delivered with the list it changed. Paging, searching and sync have no edit.
struct HistoryEdit: Equatable {
    let id = UUID()
    let publication: UInt64
    let animated: Bool
    var removing: Int64?
    var selection: [Int64] = []

    func after(_ previous: HistoryEdit?) -> HistoryEdit? {
        id == previous?.id ? nil : self
    }

    func visibleSelection(in items: [ClipboardItem]) -> [Int64] {
        guard !selection.isEmpty else { return [] }
        let loaded = Set(items.compactMap(\.id))
        return selection.filter(loaded.contains)
    }
}

/// Keep AppKit's frames, hit testing and view reuse at their final geometry. Only the
/// presentation layers move. A second edit starts where the previous one is on screen.
@MainActor
final class HistoryEditAnimation {
    private static let movement = "history.move"
    private static let appearance = "history.appear"
    private static let removal = "history.remove"
    private var origins: [Int64: CGPoint] = [:]
    private var visible = Set<Int64>()

    init?<Cell: NSView>(
        _ edit: HistoryEdit?, in scroll: NSScrollView,
        cells: [Int: Cell], id: (Cell) -> Int64?
    ) {
        guard edit?.animated == true, !cells.isEmpty else { return nil }
        let viewport = scroll.contentView.bounds
        for cell in cells.values {
            guard let key = id(cell), let layer = cell.layer else { continue }
            let shown = layer.animation(forKey: Self.movement) == nil ? layer : layer.presentation() ?? layer
            let frame = cell.frame.offsetBy(dx: shown.position.x - layer.position.x, dy: shown.position.y - layer.position.y)
            origins[key] = CGPoint(x: frame.minX - viewport.minX, y: frame.minY - viewport.minY)
            if frame.intersects(viewport), cell.alphaValue > 0 { visible.insert(key) }
        }
    }

    /// The recycler needs the union of the two viewports until the old content has slid out.
    func keeps(_ id: Int64?) -> Bool {
        id.map(visible.contains) ?? false
    }

    func play<Cell: NSView>(
        in scroll: NSScrollView, pitch: CGFloat, cells: [Int: Cell], id: (Cell) -> Int64?,
        completion: @escaping @MainActor () -> Void
    ) {
        let viewport = scroll.contentView.bounds
        let now = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { completion() } }
        var shifts: [(CALayer, CGPoint)] = []
        var entering: [CALayer] = []
        for cell in cells.values {
            guard let key = id(cell), let layer = cell.layer else { continue }
            layer.removeAnimation(forKey: Self.movement)
            if let old = origins[key], !Self.isRemoving(cell) {
                let offset = CGPoint(x: old.x - cell.frame.minX + viewport.minX, y: old.y - cell.frame.minY + viewport.minY)
                if offset != .zero { shifts.append((layer, offset)) }
            } else {
                layer.removeAnimation(forKey: Self.removal)
                // Preloaded cells slide into view with the scroll. Never pin their opacity to zero.
                if cell.frame.intersects(viewport), cell.alphaValue > 0 { entering.append(layer) }
            }
        }
        // Share one progress curve so neighbours never cross. Reversing a partial slide
        // takes only the corresponding fraction of the time for a full slot.
        let distance = shifts.reduce(CGFloat.zero) { max($0, hypot($1.1.x, $1.1.y)) }
        let duration = Const.hideDuration * min(1, distance / pitch)
        for (layer, offset) in shifts {
            let shift = CABasicAnimation(keyPath: "position")
            shift.isAdditive = true
            shift.fromValue = offset
            shift.toValue = CGPoint.zero
            shift.beginTime = layer.convertTime(now, from: nil)
            shift.fillMode = .backwards
            shift.duration = duration
            shift.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(shift, forKey: Self.movement)
        }
        // Make space before showing the returning content, the reverse of a removal.
        for layer in entering {
            Self.fade(layer, showing: true, at: now + duration)
        }
        CATransaction.commit()
    }

    static func fadeOut(_ views: [NSView]) async {
        let layers = views.compactMap(\.layer)
        guard !layers.isEmpty else { return }
        await withCheckedContinuation { finished in
            CATransaction.begin()
            CATransaction.setCompletionBlock { finished.resume() }
            let now = CACurrentMediaTime()
            for layer in layers { fade(layer, showing: false, at: now) }
            CATransaction.commit()
        }
    }

    private static func fade(_ layer: CALayer, showing: Bool, at start: CFTimeInterval) {
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = showing ? 0 : (layer.presentation() ?? layer).opacity
        opacity.toValue = showing ? layer.opacity : 0
        opacity.duration = Const.showDuration
        opacity.timingFunction = CAMediaTimingFunction(name: showing ? .easeOut : .easeIn)
        opacity.beginTime = layer.convertTime(start, from: nil)
        opacity.fillMode = .both
        opacity.isRemovedOnCompletion = showing
        if !showing { layer.removeAnimation(forKey: appearance) }
        layer.add(opacity, forKey: showing ? appearance : removal)
    }

    static func isRemoving(_ view: NSView) -> Bool {
        view.layer?.animation(forKey: removal) != nil
    }

    private static let keys = [movement, appearance, removal]

    /// The hit region is at the final position, even while the layer is elsewhere.
    static func isTransitioning(_ view: NSView) -> Bool {
        guard let layer = view.layer else { return false }
        return keys.contains { layer.animation(forKey: $0) != nil }
    }

    static func reset(_ view: NSView) {
        for key in keys { view.layer?.removeAnimation(forKey: key) }
    }
}
