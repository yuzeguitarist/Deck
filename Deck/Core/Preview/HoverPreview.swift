// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Foundation

/// Which row of a list shows its preview beside the list, from where the pointer is.
///
/// The preview opens when the pointer has rested on a row, and then follows it from row to row at once. Only on the way to
/// the preview, which leads across other rows, it stays what it is. It closes when the pointer is on no row and not in it.
nonisolated struct HoverPreview<Row: Hashable> {
    enum Place: Equatable {
        case row(Row), preview, elsewhere
    }

    /// From coming to a row until its preview opens. A choice of taste: who only crosses the list sees nothing.
    static var rest: TimeInterval { 0.2 }
    /// How long the pointer may halt on its way. A choice of taste.
    static var halt: TimeInterval { 0.3 }

    private(set) var shown: Row?
    /// When the pointer has been where it is for long enough to matter. The owner calls `settle` then.
    private(set) var deadline: TimeInterval?
    private var place = Place.elsewhere
    private var pointer = CGPoint.zero
    private var isHeld = false
    /// Where the pointer was last on the row that is shown or in the preview.
    private var start = CGPoint.zero
    /// The part of the way from there to the preview that the pointer has behind it.
    private var progress: CGFloat = 0

    /// `preview` is where the preview stands, in the coordinates of `point`.
    mutating func move(to point: CGPoint, over newPlace: Place, preview: CGRect?, at now: TimeInterval) {
        let isArrival = newPlace != place
        place = newPlace
        pointer = point
        guard !isHeld else { return }
        if isSettled {
            rest(here: shown)
        } else if shown == nil {
            if isArrival { deadline = now + Self.rest }
        } else if let part = preview.flatMap(partOfWay) {
            if part > progress {
                progress = part
                deadline = now + Self.halt
            }
        } else if case .row(let row) = place {
            rest(here: row)
        } else if deadline == nil {
            deadline = now + Self.halt
        }
    }

    /// The pointer is not there any more, and where it is nobody has said yet.
    mutating func leave(_ oldPlace: Place, at now: TimeInterval) {
        guard place == oldPlace else { return }
        place = .elsewhere
        guard !isHeld else { return }
        if shown == nil {
            deadline = nil
        } else if deadline == nil {
            deadline = now + Self.halt
        }
    }

    mutating func settle(at now: TimeInterval) {
        guard let deadline, now >= deadline else { return }
        switch place {
        case .row(let row): rest(here: row)
        case .elsewhere: close()
        case .preview: self.deadline = nil
        }
    }

    /// While a menu is open the pointer is in the menu, and nothing changes.
    mutating func hold(_ holds: Bool, at now: TimeInterval) {
        isHeld = holds
        deadline = holds || isSettled ? nil : now + (shown == nil ? Self.rest : Self.halt)
    }

    /// Opens without the pointer.
    mutating func open(_ row: Row) {
        rest(here: row)
    }

    /// The row under the pointer opens again only after the pointer has left it.
    mutating func close() {
        shown = nil
        deadline = nil
        if place == .preview { place = .elsewhere }
    }

    /// Rows that are gone show nothing.
    mutating func keep(_ rows: some Collection<Row>, at now: TimeInterval) {
        if let shown, !rows.contains(shown) {
            close()
            if !isHeld, !isSettled { deadline = now + Self.rest }
        }
        if case .row(let row) = place, !rows.contains(row) { leave(place, at: now) }
    }

    private mutating func rest(here row: Row?) {
        shown = row
        deadline = nil
        start = pointer
        progress = 0
    }

    /// The row that shows if the pointer stays where it is.
    var next: Row? {
        if deadline != nil, case .row(let row) = place { row } else { shown }
    }

    /// Whether what is shown belongs to where the pointer is.
    private var isSettled: Bool {
        switch place {
        case .row(let row): shown == row
        case .preview: true
        case .elsewhere: shown == nil
        }
    }

    /// How much of the way to the preview the pointer has behind it. The way begins where the pointer left and widens to the
    /// whole edge of the preview. Nil beside it.
    private func partOfWay(to preview: CGRect) -> CGFloat? {
        let edge = start.x > preview.midX ? preview.maxX : preview.minX
        let part = (pointer.x - start.x) / (edge - start.x)
        guard part > 0, part <= 1 else { return nil }
        let (low, high) = (start.y + (preview.minY - start.y) * part, start.y + (preview.maxY - start.y) * part)
        return (low...high).contains(pointer.y) ? part : nil
    }
}
