// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// Which clips of other devices get their data now. A few at a time, so that one whose parts are still on their way
/// holds up none of the others, and one whose data did not come waits longer each time before it is asked for again.
nonisolated struct BlobFetches {
    typealias Instant = ContinuousClock.Instant
    enum Sources { case all, nearby }

    /// How many are fetched at once.
    let width: Int
    private(set) var running: [String: Sources] = [:]
    private var missing: [String: (attempts: Int, next: Instant)] = [:]
    private var offered: Set<String> = []

    init(width: Int = 3) {
        self.width = width
    }

    /// A phone may only be here for a few seconds. An old request still owns its partial file.
    mutating func sourceChanged() {
        offered = Set(missing.keys).union(running.keys)
    }

    /// Those that begin now among the clips that wait for their data. Each runs until `end`.
    mutating func begin(among waiting: some Sequence<String>, at now: Instant = .now) -> [String] {
        var started: [String] = []
        for id in waiting where running.count < width && running[id] == nil {
            let visit = offered.remove(id) != nil
            let due = missing[id].map { $0.next <= now } ?? true
            guard due || visit else { continue }
            running[id] = due ? .all : .nearby
            started.append(id)
        }
        return started
    }

    mutating func end(_ id: String, isHere: Bool, at now: Instant = .now) {
        let sources = running.removeValue(forKey: id)
        if isHere {
            offered.remove(id)
            missing[id] = nil
            return
        }
        // A visit does not consume or postpone the scheduled iCloud retry (Missing.tla).
        guard sources == .all else { return }
        let attempts = (missing[id]?.attempts ?? 0) + 1
        missing[id] = (attempts, now + .seconds(min(1 << min(attempts, 12), 3600)))
    }

    /// When one whose data did not come may be asked for again. Those that no longer wait are forgotten.
    mutating func nextTry(among waiting: Set<String>) -> Instant? {
        offered.formIntersection(waiting)
        missing = missing.filter { waiting.contains($0.key) }
        return missing.compactMap { running[$0.key] == nil ? $0.value.next : nil }.min()
    }
}
