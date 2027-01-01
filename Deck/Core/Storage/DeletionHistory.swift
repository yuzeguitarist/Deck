// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// One entry per committed gesture. Only a successful restore consumes the newest entry.
nonisolated struct DeletionHistory<Batch> {
    let byteLimit: Int
    private(set) var bytes = 0
    private var entries: [(batch: Batch, bytes: Int)] = []

    init(byteLimit: Int) {
        self.byteLimit = byteLimit
    }

    var last: Batch? { entries.last?.batch }

    mutating func record(_ batch: Batch, bytes cost: Int) {
        precondition(cost > 0 && cost <= byteLimit)
        var evicted = 0
        while bytes > byteLimit - cost {
            bytes -= entries[evicted].bytes
            evicted += 1
        }
        entries.removeFirst(evicted)
        entries.append((batch, cost))
        bytes += cost
    }

    mutating func didRestore() {
        bytes -= entries.removeLast().bytes
    }

    mutating func discard(where shouldDiscard: (Batch) -> Bool) {
        entries.removeAll { entry in
            guard shouldDiscard(entry.batch) else { return false }
            bytes -= entry.bytes
            return true
        }
    }

    mutating func clear() {
        entries.removeAll()
        bytes = 0
    }
}
