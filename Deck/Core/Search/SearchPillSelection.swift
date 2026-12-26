// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Keeps the insertion point and the selection of the search field out of the middle of its pills: a rule is
/// passed, selected and deleted as one piece.
nonisolated enum SearchPillSelection {
    /// Where the insertion point goes instead of `proposed`. Keys pass a pill in the direction in which they
    /// move; a click goes to the nearer end.
    static func caret(proposed: Int, previous: Int, pills: [NSRange], isPointer: Bool) -> Int {
        guard let pill = pills.first(where: { proposed > $0.location && proposed < NSMaxRange($0) }) else { return proposed }
        if !isPointer {
            if previous >= NSMaxRange(pill) { return pill.location }
            if previous <= pill.location { return NSMaxRange(pill) }
        }
        return proposed - pill.location <= NSMaxRange(pill) - proposed ? pill.location : NSMaxRange(pill)
    }

    /// The selection instead of `proposed`: it takes a pill whole, and when keys make it smaller, it lets go of
    /// the whole pill.
    static func selection(proposed: NSRange, current: NSRange, pills: [NSRange], isPointer: Bool) -> NSRange {
        let isShrinking = !isPointer && proposed.length < current.length
            && proposed.location >= current.location && NSMaxRange(proposed) <= NSMaxRange(current)
        var (start, end) = (proposed.location, NSMaxRange(proposed))
        for pill in pills {
            let pillEnd = NSMaxRange(pill)
            if start > pill.location, start < pillEnd { start = isShrinking ? pillEnd : pill.location }
            if end > pill.location, end < pillEnd { end = isShrinking ? pill.location : pillEnd }
        }
        return end >= start ? NSRange(location: start, length: end - start) : NSRange(location: isShrinking ? end : start, length: 0)
    }
}
