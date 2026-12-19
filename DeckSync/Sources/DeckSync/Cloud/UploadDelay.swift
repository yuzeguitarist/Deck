// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// A short batching window, never a confirmation. Every item stays in the normal
/// outbox until CloudKit saves it. Restarting without these receipts sends it at once.
struct UploadDelay: Equatable, Sendable {
    let count: Int
    let until: ContinuousClock.Instant

    static func forCopies(
        on replica: isolated Replica, local: String, receipts: [String: [UInt64: ContinuousClock.Instant]], now: ContinuousClock.Instant
    ) throws -> UploadDelay? {
        guard !receipts.isEmpty, !receipts.values.contains(where: \.isEmpty) else { return nil }
        var devices: Set<String> = []
        for (key, document) in try replica.documents(.device) where document.isAlive {
            guard DeviceProfile(id: key.id, document) != nil else { return nil }
            devices.insert(key.id)
        }
        guard devices.remove(local) != nil, devices == Set(receipts.keys) else { return nil }
        let names = try replica.unsentNames(.now, limit: LiveCopies.limit + 1)
        guard !names.isEmpty, names.count <= LiveCopies.limit else { return nil }
        var originals: Set<Replica.Blob> = []
        var until = now + .seconds(30)
        for name in names {
            guard let item = try replica.outgoing(name), item.key.kind == .clip, item.document.isAlive,
                item.document.newest.device == replica.device, Clip(id: item.key.id, item.document) != nil
            else { return nil }
            let version = Replica.digest(item.key, item.document)
            for peer in receipts.values {
                guard let stored = peer[version] else { return nil }
                until = min(until, stored + .seconds(30))
            }
            if let blob = Replica.Blob(of: item.key, item.document) { originals.insert(blob) }
        }
        guard until > now else { return nil }
        for task in try replica.blobTasks(limit: originals.count + 1) {
            guard task.action == .upload, task.done == 0, originals.contains(task.blob) else { return nil }
        }
        return UploadDelay(count: names.count, until: until)
    }
}
