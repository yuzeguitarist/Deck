// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// When something that iCloud refused may be tried again: soon at first, then less and less often.
struct Refusals {
    typealias Instant = ContinuousClock.Instant

    private struct Wait {
        var attempts = 0
        var until: Instant

        mutating func lengthen(at now: Instant) {
            attempts += 1
            until = now + Refusals.pause(attempts)
        }
    }

    private var records: [String: Wait] = [:]
    private var all: Wait?
    /// Whether the last answer was that iCloud has no room.
    private(set) var hasNoRoom = false

    static func pause(_ attempts: Int) -> Duration { .seconds(min(1 << min(attempts, 12), 3600)) }

    mutating func refuse(_ name: String, at now: Instant = .now) {
        records[name, default: Wait(until: now)].lengthen(at: now)
    }

    /// The answer would be the same for everything, for example because iCloud has no room.
    mutating func refuseAll(forRoom: Bool = false, at now: Instant = .now) {
        hasNoRoom = hasNoRoom || forRoom
        // The rest of a batch comes with the same answer.
        guard !holdsAll(at: now) else { return }
        var wait = all ?? Wait(until: now)
        wait.lengthen(at: now)
        all = wait
    }

    mutating func accept(_ name: String) {
        records[name] = nil
        all = nil
        hasNoRoom = false
    }

    func holdsAll(at now: Instant = .now) -> Bool { all.map { $0.until > now } ?? false }
    func holdsBack(_ name: String, at now: Instant = .now) -> Bool { records[name].map { $0.until > now } ?? false }
    var count: Int { records.count }

    /// When the next one may be tried.
    func next(after now: Instant = .now) -> Instant? {
        (records.values.map(\.until) + [all?.until].compactMap { $0 }).filter { $0 > now }.min()
    }
}
