// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// Which clips of other devices get their data now. A few at a time, so that one whose parts are still on their way
/// holds up none of the others, and one whose data did not come waits longer each time before it is asked for again.
nonisolated struct BlobFetches {
    typealias Instant = ContinuousClock.Instant

    /// How many are fetched at once.
    let width: Int
    private(set) var running: Set<String> = []
    private var missing: [String: (attempts: Int, next: Instant)] = [:]
    private var retryOnFailure: Set<String> = []

    init(width: Int = 3) {
        self.width = width
    }

    /// A phone may only be here for a few seconds. An old request still owns its partial file.
    mutating func sourceChanged() {
        missing.removeAll()
        retryOnFailure = running
    }

    /// Those that begin now among the clips that wait for their data. Each runs until `end`.
    mutating func begin(among waiting: some Sequence<String>, at now: Instant = .now) -> [String] {
        var started: [String] = []
        for id in waiting where running.count < width && !running.contains(id) && missing[id].map({ $0.next <= now }) ?? true {
            running.insert(id)
            started.append(id)
        }
        return started
    }

    mutating func end(_ id: String, isHere: Bool, at now: Instant = .now) {
        running.remove(id)
        guard retryOnFailure.remove(id) == nil, !isHere else { return missing[id] = nil }
        let attempts = (missing[id]?.attempts ?? 0) + 1
        missing[id] = (attempts, now + .seconds(min(1 << min(attempts, 12), 3600)))
    }

    /// When one whose data did not come may be asked for again. Those that no longer wait are forgotten.
    mutating func nextTry(among waiting: Set<String>) -> Instant? {
        missing = missing.filter { waiting.contains($0.key) }
        return missing.values.map(\.next).min()
    }
}
