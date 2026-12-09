// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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

    /// Puts a clip where its time belongs, and takes it from where it was. A place outside the
    /// window is left to loading, which finds the clip there.
    mutating func put(_ item: Item) {
        let target = place(item)
        items.removeAll { place($0).id == target.id }
        let index = items.firstIndex { place($0) < target } ?? items.endIndex
        guard !(index == items.startIndex && hasNewer), !(index == items.endIndex && hasOlder) else { return }
        items.insert(item, at: index)
    }
}
