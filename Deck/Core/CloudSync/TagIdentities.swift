// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// A tag as all devices see it.
nonisolated struct SyncedTag: Codable, Sendable, Equatable {
    let id: String
    var name: String
    var color: Int
    /// Tags are sorted by it.
    var position: Double
}

/// A tag of this Mac.
nonisolated struct LocalTag: Sendable, Equatable {
    let id: Int
    var name: String
    var color: Int
}

/// Which tag of this Mac is which tag on other devices. Tags here have small numbers that another
/// Mac gives to other tags, so each also has an id of its own everywhere.
nonisolated struct TagIdentities: Codable, Sendable, Equatable {
    /// The tag that every Deck has.
    static let importantLocal = -2
    static let importantGlobal = "important"
    private static let lowestLocal = 5

    private struct Entry: Codable, Sendable, Equatable {
        let local: Int
        var global: String
        /// What this Mac and the other devices last agreed on. Nil for a tag that they do not
        /// know yet.
        var agreed: SyncedTag?
    }

    private var entries: [Entry] = []
    /// Tags that were deleted here and that other devices still have.
    private(set) var removed: [String] = []

    func global(for local: Int) -> String? {
        local == Self.importantLocal ? Self.importantGlobal : entries.first { $0.local == local }?.global
    }

    func local(for global: String) -> Int? {
        global == Self.importantGlobal ? Self.importantLocal : entries.first { $0.global == global }?.local
    }

    /// Notes which tags were made and deleted. A number that is given again later is another tag.
    mutating func follow(_ locals: [Int], newID: () -> String = { UUID().uuidString }) {
        let present = Set(locals)
        removed += entries.filter { !present.contains($0.local) && $0.agreed != nil }.map(\.global)
        entries.removeAll { !present.contains($0.local) }
        for local in locals where !entries.contains(where: { $0.local == local }) {
            entries.append(Entry(local: local, global: newID()))
        }
    }

    mutating func forgetRemoved(_ ids: [String]) {
        removed.removeAll { ids.contains($0) }
    }

    /// Forgets what other devices know, for a start from nothing.
    mutating func forgetAgreements() {
        removed = []
        for index in entries.indices { entries[index].agreed = nil }
    }

    struct Outcome: Sendable, Equatable {
        /// The tags of this Mac, in the order in which they are shown.
        var local: [LocalTag] = []
        /// What other devices have to hear.
        var write: [SyncedTag] = []
        var delete: [String] = []
        /// Tags of this Mac that were deleted on another device.
        var cleared: [Int] = []
    }

    /// Brings together what was changed here and elsewhere since the last agreement. Where both
    /// sides changed the same value, this Mac wins.
    /// - Parameters:
    ///   - local: The tags of this Mac in the order in which they are shown.
    ///   - remote: The tags that the replica has.
    ///   - deleted: The tags that were deleted on any device.
    mutating func reconcile(local: [LocalTag], remote: [SyncedTag], deleted: Set<String>) -> Outcome {
        var outcome = Outcome()
        let known = Dictionary(remote.map { ($0.id, $0) }) { first, _ in first }
        outcome.delete = removed.filter { known[$0] != nil }

        follow(local.map(\.id))
        adoptNames(of: local, from: remote)

        var tags: [(tag: SyncedTag, local: Int)] = []
        for tag in local {
            guard let index = entries.firstIndex(where: { $0.local == tag.id }) else { continue }
            let entry = entries[index]
            if known[entry.global] == nil, deleted.contains(entry.global) {
                outcome.cleared.append(tag.id)
                entries.remove(at: index)
                continue
            }
            var merged = known[entry.global] ?? SyncedTag(id: entry.global, name: tag.name, color: tag.color, position: .nan)
            if let agreed = entry.agreed {
                if tag.name != agreed.name { merged.name = tag.name }
                if tag.color != agreed.color { merged.color = tag.color }
            }
            tags.append((merged, tag.id))
        }

        let arrivals = remote.filter { tag in self.local(for: tag.id) == nil && !removed.contains(tag.id) }
        for tag in arrivals.sorted(by: Self.isBefore) {
            let number = Self.nextLocal(after: entries.map(\.local).max())
            entries.append(Entry(local: number, global: tag.id))
            tags.append((tag, number))
        }

        let order = order(of: tags.map(\.tag), arrivals: Set(arrivals.map(\.id)), known: known)
        let positions = Self.positions(for: order, known: known.mapValues(\.position))
        let byID = Dictionary(tags.map { ($0.tag.id, $0) }) { first, _ in first }
        for id in order {
            guard let found = byID[id], let index = entries.firstIndex(where: { $0.global == id }) else { continue }
            var tag = found.tag
            tag.position = positions[id] ?? 0
            outcome.local.append(LocalTag(id: found.local, name: tag.name, color: tag.color))
            if tag != known[id] { outcome.write.append(tag) }
            entries[index].agreed = tag
        }
        return outcome
    }

    /// A tag that other devices do not know yet is the same as theirs when it has the same name.
    private mutating func adoptNames(of local: [LocalTag], from remote: [SyncedTag]) {
        func plain(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        var taken = Set(entries.map(\.global)).intersection(remote.map(\.id)).union(removed)
        for tag in local {
            guard let index = entries.firstIndex(where: { $0.local == tag.id }), entries[index].agreed == nil,
                  !taken.contains(entries[index].global),
                  let twin = remote.sorted(by: Self.isBefore).first(where: { !taken.contains($0.id) && plain($0.name) == plain(tag.name) })
            else { continue }
            entries[index].global = twin.id
            taken.insert(twin.id)
        }
    }

    static func nextLocal(after last: Int?) -> Int {
        let number = max(last ?? 0, lowestLocal - 1) + 1
        return number == HistoryRecord.sensitiveTagId ? number + 1 : number
    }

    private static func isBefore(_ lhs: SyncedTag, _ rhs: SyncedTag) -> Bool {
        lhs.position != rhs.position ? lhs.position < rhs.position : lhs.id < rhs.id
    }

    /// The order of this Mac when it was changed here, otherwise that of the other devices.
    private func order(of tags: [SyncedTag], arrivals: Set<String>, known: [String: SyncedTag]) -> [String] {
        let here = tags.filter { !arrivals.contains($0.id) }.map(\.id)
        let agreed = entries.compactMap(\.agreed).sorted(by: Self.isBefore).map(\.id).filter(here.contains)
        let agreedHere = here.filter(agreed.contains)
        var order: [String]
        if agreedHere != agreed {
            order = here
        } else {
            order = here.filter { known[$0] != nil }.sorted { Self.isBefore(known[$0]!, known[$1]!) }
            for (index, id) in here.enumerated() where known[id] == nil {
                let previous = index > 0 ? order.firstIndex(of: here[index - 1]) : nil
                order.insert(id, at: previous.map { $0 + 1 } ?? 0)
            }
        }
        for tag in tags where arrivals.contains(tag.id) {
            let previous = order.lastIndex { known[$0].map { Self.isBefore($0, tag) } ?? false }
            order.insert(tag.id, at: previous.map { $0 + 1 } ?? 0)
        }
        return order
    }

    /// Puts the person's tags in this order into the places that they have between the fixed ones.
    static func arranging(_ tags: [Int], in display: [Int], fixed: Set<Int>) -> [Int] {
        var rest = tags[...]
        return display.compactMap { fixed.contains($0) ? $0 : rest.popFirst() } + rest
    }

    /// Positions that rise in this order and change as few of the known ones as possible.
    static func positions(for order: [String], known: [String: Double]) -> [String: Double] {
        let kept = longestRise(in: order.map { known[$0] })
        var result: [String: Double] = [:]
        for index in kept { result[order[index]] = known[order[index]] }
        var index = 0
        while index < order.count {
            guard result[order[index]] == nil else { index += 1; continue }
            let end = order[index...].firstIndex { result[$0] != nil } ?? order.endIndex
            let low = index > 0 ? result[order[index - 1]] : nil
            let high = end < order.endIndex ? result[order[end]] : nil
            let count = Double(end - index)
            for (offset, id) in order[index..<end].enumerated() {
                let step = Double(offset + 1)
                switch (low, high) {
                case (let low?, let high?): result[id] = low + (high - low) * step / (count + 1)
                case (let low?, nil): result[id] = low + step
                case (nil, let high?): result[id] = high - count + step - 1
                case (nil, nil): result[id] = step
                }
            }
            index = end
        }
        return result
    }

    /// The places of the longest series of rising values.
    private static func longestRise(in values: [Double?]) -> [Int] {
        var lengths = Array(repeating: 0, count: values.count)
        var previous: [Int?] = Array(repeating: nil, count: values.count)
        for index in values.indices {
            guard let value = values[index] else { continue }
            lengths[index] = 1
            for earlier in 0..<index where lengths[earlier] + 1 > lengths[index] {
                guard let other = values[earlier], other < value else { continue }
                lengths[index] = lengths[earlier] + 1
                previous[index] = earlier
            }
        }
        var result: [Int] = []
        var place = lengths.indices.max { lengths[$0] < lengths[$1] }.flatMap { lengths[$0] > 0 ? $0 : nil }
        while let current = place {
            result.append(current)
            place = previous[current]
        }
        return result.reversed()
    }
}
