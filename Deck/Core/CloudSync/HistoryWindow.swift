// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// The part of the history that a list has loaded, newest first.
nonisolated struct HistoryWindow<Item> {
    struct Place: Comparable {
        let timestamp: Int64
        let id: Int64

        static func < (lhs: Place, rhs: Place) -> Bool {
            lhs.timestamp != rhs.timestamp ? lhs.timestamp < rhs.timestamp : lhs.id < rhs.id
        }
    }

    private(set) var items: [Item]
    /// Whether there are clips beyond the ends of the list.
    let hasNewer: Bool
    let hasOlder: Bool
    let place: (Item) -> Place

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

    /// Puts a clip where its time belongs, and takes it from where it was. A place outside the
    /// window is left to loading, which finds the clip there. The window ends where it ended
    /// before, so a clip at an end stays when only what it says changes.
    mutating func put(_ item: Item) {
        let target = place(item)
        guard let newest = items.first.map(place), let oldest = items.last.map(place) else {
            if !hasNewer, !hasOlder { items.append(item) }
            return
        }
        items.removeAll { place($0).id == target.id }
        guard !(hasNewer && newest < target), !(hasOlder && target < oldest) else { return }
        let index = items.firstIndex { place($0) < target } ?? items.endIndex
        items.insert(item, at: index)
    }
}
