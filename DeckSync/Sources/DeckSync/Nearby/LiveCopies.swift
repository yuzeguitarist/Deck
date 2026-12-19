// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// A small window on one authenticated network route. The Bluetooth copy carries no
/// checkpoint, so it cannot hide older changes that the network has yet to deliver.
struct LiveCopies {
    static let limit = 16
    private struct Pending {
        let key: DocumentKey
        let version: UInt64
        let due: ContinuousClock.Instant
    }

    private var pending: [Pending] = []
    var timer: Task<Void, Never>?
    var next: ContinuousClock.Instant? { pending.first?.due }

    mutating func watch(_ changes: [Replica.Change], now: ContinuousClock.Instant = .now) {
        for change in changes.suffix(Self.limit) where change.key.kind == .clip && change.origin == .person {
            pending.removeAll { $0.key == change.key }
            let document = change.after
            guard document.isAlive, document.size <= 4096,
                let clip = Clip(id: change.key.id, document), clip.content.blob == nil
            else { continue }
            pending.append(Pending(key: change.key, version: Replica.digest(change.key, document), due: now + .milliseconds(650)))
        }
        if pending.count > Self.limit { pending.removeFirst(pending.count - Self.limit) }
    }

    mutating func received(_ versions: [UInt64]) {
        pending.removeAll { versions.contains($0.version) }
        if pending.isEmpty {
            timer?.cancel()
            timer = nil
        }
    }

    mutating func takeDue(at now: ContinuousClock.Instant = .now) -> [(DocumentKey, UInt64)] {
        let due = pending.prefix { $0.due <= now }
        pending.removeFirst(due.count)
        return due.map { ($0.key, $0.version) }
    }
}
