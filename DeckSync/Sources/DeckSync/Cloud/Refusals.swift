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
    private var retryAfter: Instant?
    /// The smallest original that iCloud had no room for, and until when originals of its size or larger wait.
    private var room: (size: Int, until: Instant)?
    private var isFull = false
    /// How long an original waits when iCloud has no room for it, unless another one is accepted before.
    static let roomPause = Duration.seconds(3600)

    /// Whether something waits because iCloud has no room.
    var hasNoRoom: Bool { isFull || room != nil }

    static func pause(_ attempts: Int) -> Duration { .seconds(min(1 << min(attempts, 12), 3600)) }

    mutating func refuse(_ name: String, at now: Instant = .now) {
        records[name, default: Wait(until: now)].lengthen(at: now)
    }

    /// The answer would be the same for everything, for example because iCloud has no room.
    mutating func refuseAll(forRoom: Bool = false, after delay: Duration? = nil, at now: Instant = .now) {
        isFull = isFull || forRoom
        // Count a batch only once and honor the longest delay requested by the server.
        var wait = all ?? Wait(until: now)
        if wait.until <= now { wait.lengthen(at: now) }
        if let delay, delay > .zero {
            retryAfter = max(retryAfter ?? now, now + delay)
            wait.until = max(wait.until, now + delay)
        }
        all = wait
    }

    /// Coming to the foreground or getting a new connection cannot shorten a server delay.
    mutating func retry(at now: Instant = .now) {
        let deadline = retryAfter
        self = Refusals()
        if let deadline, deadline > now {
            retryAfter = deadline
            all = Wait(until: deadline)
        }
    }

    /// iCloud has no room for an original of `size` bytes. Smaller ones and documents may still fit.
    mutating func refuseRoom(for size: Int, at now: Instant = .now) {
        room = (min(size, room?.size ?? .max), now + Self.roomPause)
    }

    /// iCloud took something, so it may have room again.
    mutating func accept(_ name: String) {
        records[name] = nil
        all = nil
        room = nil
        isFull = false
    }

    func holdsAll(at now: Instant = .now) -> Bool { all.map { $0.until > now } ?? false }
    func holdsBack(_ name: String, at now: Instant = .now) -> Bool { records[name].map { $0.until > now } ?? false }
    /// Give a failed group one more chance together, then send the outstanding records separately.
    func repeatedlyRefused(_ name: String) -> Bool { (records[name]?.attempts ?? 0) >= 2 }
    func holdsBack(size: Int, at now: Instant = .now) -> Bool { room.map { size >= $0.size && $0.until > now } ?? false }
    var count: Int { records.count }

    /// When the next one may be tried.
    func next(after now: Instant = .now) -> Instant? {
        (records.values.map(\.until) + [all?.until, room?.until].compactMap { $0 }).filter { $0 > now }.min()
    }
}
