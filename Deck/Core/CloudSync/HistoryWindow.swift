// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// The part of a list that is loaded, in the order of its places.
nonisolated struct HistoryWindow<Item> {
    private(set) var items: [Item]
    /// Whether there are clips beyond the ends of the list.
    private(set) var hasNewer: Bool
    private(set) var hasOlder: Bool
    let place: (Item) -> HistoryPlace

    /// Where the history begins, behind the clips in front of it.
    var historyStart: Int {
        items.firstIndex { !place($0).isInFront } ?? items.endIndex
    }

    /// Where the list opens: at its newest clip, which leads either the clips in front or the history.
    var opening: Int? {
        guard let first = items.first.map(place) else { return nil }
        let start = historyStart
        return start < items.endIndex && first.isOlder(than: place(items[start])) ? start : 0
    }

    /// The two neighbours left at the ends after removing a selection. An end that is still
    /// here may grow back to its original extent. An end on a different page must stay put.
    struct Edges {
        let newest: Int64?
        let oldest: Int64?
    }

    func edges(removing ids: Set<Int64>) -> Edges {
        let kept = { (item: Item) in !ids.contains(place(item).id) }
        return Edges(newest: items.first(where: kept).map(place)?.id, oldest: items.last(where: kept).map(place)?.id)
    }

    mutating func restore(_ saved: [Item], at edges: Edges?) {
        let first = items.first.map(place)
        let last = items.last.map(place)
        let upperBound = hasNewer && edges?.newest != first?.id ? first : nil
        let lowerBound = hasOlder && edges?.oldest != last?.id ? last : nil
        let loaded = Set(items.map { place($0).id })
        let visible = saved.filter { item in
            let key = place(item)
            if let upperBound, upperBound < key { return false }
            if let lowerBound, key < lowerBound { return false }
            return !loaded.contains(key.id)
        }
        guard !visible.isEmpty else { return }
        items.append(contentsOf: visible)
        items.sort { place($0) > place($1) }
    }

    /// Puts a clip where it belongs, and takes it from where it was. A place outside the
    /// window is left to loading, which finds the clip there. The window ends where it ended
    /// before, so a clip at an end stays when only what it says changes.
    /// Returns whether the clip is in the window now.
    @discardableResult
    mutating func put(_ item: Item) -> Bool {
        let target = place(item)
        guard let newest = items.first.map(place), let oldest = items.last.map(place) else {
            guard !hasNewer, !hasOlder else { return false }
            items.append(item)
            return true
        }
        items.removeAll { place($0).id == target.id }
        guard !(hasNewer && newest < target), !(hasOlder && target < oldest) else { return false }
        let index = items.firstIndex { place($0) < target } ?? items.endIndex
        items.insert(item, at: index)
        return true
    }

    /// Changes what clips say. Their places stay.
    mutating func update(_ change: (inout [Item]) -> Void) {
        change(&items)
    }

    /// Returns whether a clip of the window went.
    @discardableResult
    mutating func remove(_ ids: Set<Int64>) -> Bool {
        let count = items.count
        items.removeAll { ids.contains(place($0).id) }
        return items.count < count
    }

    /// Keeps up to `count` clips on each side of where the list opens.
    mutating func narrow(to count: Int) {
        guard let opening else { return }
        let kept = max(0, opening - count)..<min(items.count, opening + count)
        hasNewer = hasNewer || kept.lowerBound > 0
        hasOlder = hasOlder || kept.upperBound < items.count
        items = Array(items[kept])
    }
}
