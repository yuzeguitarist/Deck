// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// A small window on one authenticated network route. The Bluetooth copy carries no
/// checkpoint, so it cannot hide older changes that the network has yet to deliver.
struct LiveCopies {
    static let limit = 16
    private struct Pending {
        let key: DocumentKey
        let version: UInt64
        let started: ContinuousClock.Instant
        let due: ContinuousClock.Instant
    }

    private var pending: [Pending] = []
    var timer: (due: ContinuousClock.Instant, task: Task<Void, Never>)?
    var next: ContinuousClock.Instant? { pending.lazy.map(\.due).min() }

    // Measure through the peer's commit. One sample per batch, on this connection only.
    // The smoothing follows RFC 6298. These are application deadlines, not TCP timers.
    private var samples = 0
    private var mean = Duration.zero
    private var deviation = Duration.zero
    private var onTime = UInt8.max

    func patience(bytes: Int) -> Duration {
        guard samples >= 3 else { return .milliseconds(650) }
        let estimate = max(.milliseconds(180), mean + deviation * 4)
        // Allow about another 100 ms for a full 4 KiB copy. Repeated missed batches
        // bring the backup forward, by at most half the estimated wait.
        let fraction = 0.5 + Double(onTime.nonzeroBitCount) / 16
        return min(.milliseconds(1400), max(.milliseconds(180), (estimate + .microseconds(bytes * 25)) * fraction))
    }

    mutating func watch(_ changes: [Replica.Change], now: ContinuousClock.Instant = .now) {
        for change in changes.suffix(Self.limit) where change.key.kind == .clip && change.origin == .person {
            pending.removeAll { $0.key == change.key }
            let document = change.after
            guard document.isAlive, document.size <= 4096,
                let clip = Clip(id: change.key.id, document), clip.content.blob == nil
            else { continue }
            pending.append(Pending(
                key: change.key, version: Replica.digest(change.key, document), started: now, due: now + patience(bytes: document.size)))
        }
        if pending.count > Self.limit { pending.removeFirst(pending.count - Self.limit) }
    }

    mutating func received(_ versions: [UInt64], now: ContinuousClock.Instant = .now) {
        guard let last = pending.last(where: { versions.contains($0.version) }) else { return }
        pending.removeAll { versions.contains($0.version) }
        let sample = last.started.duration(to: now)
        deviation = samples == 0 ? sample / 2 : (deviation * 3 + max(mean - sample, sample - mean)) / 4
        mean = samples == 0 ? sample : (mean * 7 + sample) / 8
        samples += 1
        onTime = (onTime << 1) | 1
    }

    mutating func takeDue(at now: ContinuousClock.Instant = .now) -> [(DocumentKey, UInt64)] {
        let due = pending.filter { $0.due <= now }
        pending.removeAll { $0.due <= now }
        if !due.isEmpty { onTime <<= 1 }
        return due.map { ($0.key, $0.version) }
    }
}
