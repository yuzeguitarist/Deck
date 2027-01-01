// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// Where a clip stands in a list. The greater place is shown first.
nonisolated struct HistoryPlace: Comparable, Sendable {
    /// With the Important clips, before the history.
    var isInFront = false
    let timestamp: Int64
    let id: Int64

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.isInFront != rhs.isInFront ? rhs.isInFront : lhs.isOlder(than: rhs)
    }

    /// Time alone, wherever the two stand.
    func isOlder(than other: Self) -> Bool {
        timestamp != other.timestamp ? timestamp < other.timestamp : id < other.id
    }
}

/// The order of a list. The places of its clips and the scans that read it both come from here.
nonisolated enum HistoryOrder: Sendable {
    case newestFirst
    /// The Important clips, then the rest of the history, each newest first.
    case importantFirst

    /// Clips that follow each other by time alone, as they do in an index of the database.
    enum Stretch: Sendable {
        case everything, important, others
    }

    enum Direction: Sendable {
        case older, newer
    }

    struct Scan: Equatable, Sendable {
        let stretch: Stretch
        /// The clip at this place is not read again. Without one the scan starts at the end of the stretch.
        let start: HistoryPlace?
    }

    func place(isImportant: Bool, timestamp: Int64, id: Int64) -> HistoryPlace {
        HistoryPlace(isInFront: isImportant && self == .importantFirst, timestamp: timestamp, id: id)
    }

    /// Reads the list on from a place: each scan goes on where the one before it ends.
    func scans(_ direction: Direction, from place: HistoryPlace?) -> [Scan] {
        let stretches: [Stretch] = switch self {
        case .newestFirst: [.everything]
        case .importantFirst: direction == .older ? [.important, .others] : [.others, .important]
        }
        guard let place else { return stretches.map { Scan(stretch: $0, start: nil) } }
        let first: Stretch = self == .newestFirst ? .everything : place.isInFront ? .important : .others
        return stretches.drop { $0 != first }.map { Scan(stretch: $0, start: $0 == first ? place : nil) }
    }

    /// The scans from the newest clip on, and those for what is before it. That clip leads its stretch, so they all
    /// take whole stretches.
    func openingScans(at newest: HistoryPlace) -> (older: [Scan], newer: [Scan]) {
        (scans(.older, from: newest).map { Scan(stretch: $0.stretch, start: nil) }, Array(scans(.newer, from: newest).dropFirst()))
    }
}
