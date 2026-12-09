// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import Foundation

/// The originals of clips in iCloud, beside the documents of `CloudLink`. Sends those of this device a few parts at a
/// time, deletes those that belong to no clip any more, and brings those of other devices. The parts that are sealed
/// with one key are in one `BlobStore`.
actor CloudOriginals {
    /// What the link is told.
    enum Event: Sendable {
        /// A step was done. Whether something waits because iCloud has no room.
        case progress(hasNoRoom: Bool)
        case failed(any Error, hasNoRoom: Bool)
        /// There is something to send, or something that was refused may be tried again.
        case wantsToMove
    }

    /// Originals larger than this wait while the network is constrained.
    static let largeData = 100_000_000
    /// How long a reader waits for the next part of a device that is still sending, and for how long since that device
    /// saved a part last.
    static let partPatience = Duration.seconds(30)
    static let partsArriveWithin: TimeInterval = 600
    /// Parts of the data that go in one step.
    static let partsInFlight = 2

    private let replica: Replica
    private let original: @Sendable (String) async throws -> Original?
    private let partials: Partials
    private let stores: @Sendable (VaultKey.ID) -> any BlobStore
    private let currentSealer: @Sendable () async -> Sealer?
    private let verified: @Sendable () async -> Bool
    private let oldKeys: @Sendable () async throws -> [VaultKey]
    private let report: @Sendable (Event) async -> Void
    private let largeData: Int
    private let patience: Duration

    private var refusals = Refusals()
    private var wants = false
    /// Whether parts of large originals may be sent now: not in Low Data Mode.
    private var isLargeDataAllowed = true
    private var moving: Task<Void, Never>?
    private var retrying: Task<Void, Never>?
    private var isChecking = false
    /// Grows when the link stops, so that what was begun before does not count.
    private var generation = 0

    /// - Parameters:
    ///   - stores: Where the parts are that are sealed with a key.
    ///   - sealer: The key that counts now, or nil while there is none.
    ///   - verified: Whether the account and the key were those that this device knows a short while ago. Asked before
    ///     anything is sent or deleted. When the last look is old, it looks again and returns with the answer.
    ///   - oldKeys: Keys that counted before and may still have parts.
    init(
        replica: Replica, original: @escaping @Sendable (String) async throws -> Original?, partials: Partials,
        stores: @escaping @Sendable (VaultKey.ID) -> any BlobStore, sealer: @escaping @Sendable () async -> Sealer?,
        verified: @escaping @Sendable () async -> Bool,
        oldKeys: @escaping @Sendable () async throws -> [VaultKey], report: @escaping @Sendable (Event) async -> Void = { _ in },
        largeData: Int = CloudOriginals.largeData, patience: Duration = CloudOriginals.partPatience
    ) {
        self.replica = replica
        self.original = original
        self.partials = partials
        self.stores = stores
        self.currentSealer = sealer
        self.verified = verified
        self.oldKeys = oldKeys
        self.report = report
        self.largeData = largeData
        self.patience = patience
    }

    private func blobs(_ sealer: Sealer) -> CloudBlobs { CloudBlobs(store: stores(sealer.key.id), sealer: sealer) }

    /// Ends what is under way and forgets what was refused.
    func stop() {
        for task in [moving, retrying] { task?.cancel() }
        (moving, retrying) = (nil, nil)
        refusals = Refusals()
        wants = false
        generation += 1
    }

    /// Tries again what iCloud refused.
    func retry() {
        refusals = Refusals()
    }

    // MARK: Downloads

    /// See `CloudLink.blob(_:progress:)`.
    func blob(_ id: String, progress: @escaping @Sendable (Double) -> Void) async throws -> URL? {
        guard let blob = try await replica.blob(of: id), let layout = try await replica.layout(of: blob), layout.parts > 0,
            layout.size <= CloudBlobs.sizeLimit
        else { return nil }
        await partials.sweep(replica)
        let file = try partials.file(for: blob, .cloud)
        let size = Double(layout.size)
        // The key may change while it waits.
        while let sealer = await currentSealer() {
            let blobs = blobs(sealer)
            if try await blobs.download(blob, layout, into: file, progress: { progress(Double($0) / size) }) {
                partials.complete(file, of: blob)
                return file
            }
            // What counts is when the other device saved a part: the last one that the file has, or one after it. The
            // file itself changes whenever it is read.
            let length = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
            let have = min(length / layout.part, layout.parts)
            guard let last = try await blobs.lastSaved(blob, parts: max(have - 1, 0)..<layout.parts),
                last.timeIntervalSinceNow > -Self.partsArriveWithin
            else {
                if length == 0 { try? FileManager.default.removeItem(at: file) }
                return nil
            }
            try await Task.sleep(for: patience)
        }
        return nil
    }

    // MARK: Uploads and deletes

    /// Sends and deletes parts until nothing is left that may move now. It returns early when its task is cancelled.
    func moveAll() async {
        move()
        while moving != nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// Whether parts of originals over 100 MB may be sent. The link counts again what goes now.
    func setLargeDataAllowed(_ isAllowed: Bool) async {
        guard isAllowed != isLargeDataAllowed else { return }
        isLargeDataAllowed = isAllowed
        await report(isAllowed ? .wantsToMove : .progress(hasNoRoom: refusals.hasNoRoom))
    }

    /// Bytes of originals that iCloud does not have yet: those that go now, and those that wait for another network.
    func bytesLeft() async -> (moving: Int, waiting: Int) {
        var bytes = (moving: 0, waiting: 0)
        for task in (try? await replica.blobTasks()) ?? [] where task.action == .upload {
            let left = task.size - task.size * task.done / max(task.parts, 1)
            if !isLargeDataAllowed, task.size > largeData { bytes.waiting += left } else { bytes.moving += left }
        }
        return bytes
    }

    /// Does what is to do for large data, a few parts at a time and always for the newest copy first, so a new
    /// picture goes before a long video. What fails is tried again later and does not hold up the rest.
    func move() {
        wants = true
        guard moving == nil else { return }
        moving = Task {
            // The key may have been replaced since the last look, which a task of the system may find hours old.
            guard await verified(), let sealer = await currentSealer() else {
                if !Task.isCancelled { moving = nil }
                return
            }
            let blobs = blobs(sealer)
            while wants {
                wants = false
                while let task = await nextTask() {
                    do {
                        try await step(task, blobs)
                        guard !Task.isCancelled else { return }
                        refusals.accept(task.blob.id)
                        await report(.progress(hasNoRoom: refusals.hasNoRoom))
                    } catch {
                        guard !Task.isCancelled else { return }
                        Self.refuse(error, of: task, in: &refusals)
                        await report(.failed(error, hasNoRoom: refusals.hasNoRoom))
                    }
                }
                guard !Task.isCancelled else { return }
            }
            moving = nil
            waitForRefused()
        }
    }

    private func waitForRefused() {
        retrying?.cancel()
        retrying = nil
        guard let next = refusals.next() else { return }
        retrying = Task {
            try? await Task.sleep(until: next, tolerance: .seconds(1))
            if !Task.isCancelled { await report(.wantsToMove) }
        }
    }

    /// What a failure of large data holds back. When iCloud has no room for an original, only originals at least as
    /// large wait: documents and smaller originals may still fit.
    static func refuse(_ error: any Error, of task: Replica.BlobTask, in refusals: inout Refusals, at now: Refusals.Instant = .now) {
        if (error as? CKError)?.code == .quotaExceeded {
            refusals.refuseRoom(for: task.size, at: now)
        } else if holdsForAll(error) {
            refusals.refuseAll(at: now)
        } else {
            refusals.refuse(task.blob.id, at: now)
        }
    }

    /// Whether the next request would fail in the same way.
    private static func holdsForAll(_ error: any Error) -> Bool {
        switch (error as? CKError)?.code {
        case .networkUnavailable, .networkFailure, .notAuthenticated, .requestRateLimited, .serviceUnavailable,
            .zoneBusy, .accountTemporarilyUnavailable: true
        default: false
        }
    }

    private func nextTask() async -> Replica.BlobTask? {
        guard !Task.isCancelled, !refusals.holdsAll() else { return nil }
        var limit = refusals.count + 16
        while let tasks = try? await replica.blobTasks(limit: limit) {
            if let task = tasks.first(where: mayMove) { return task }
            guard tasks.count == limit else { return nil }
            limit *= 4
        }
        return nil
    }

    private func mayMove(_ task: Replica.BlobTask) -> Bool {
        guard !refusals.holdsBack(task.blob.id) else { return false }
        guard task.action == .upload else { return true }
        return !refusals.holdsBack(size: task.size) && (isLargeDataAllowed || task.size <= largeData)
    }

    /// A replica that was made anew knows the clips of this device from iCloud and not which of their originals had
    /// not been sent.
    func check() {
        guard !isChecking else { return }
        isChecking = true
        let mine = generation
        Task {
            defer { isChecking = false }
            do {
                guard let sealer = await currentSealer(), try await replica.state(CloudLink.StateKey.checkedBlobs) == nil else { return }
                let missing = try await blobs(sealer).missing(replica.blobs().map { ($0.blob, $0.layout.parts) })
                guard mine == generation else { return }
                try await replica.sendAgain(missing)
                try await replica.setState(CloudLink.StateKey.checkedBlobs, Data([1]))
                if !missing.isEmpty { await report(.wantsToMove) }
            } catch {
                await report(.failed(error, hasNoRoom: refusals.hasNoRoom))
            }
        }
    }

    /// Deletes all parts of a copy, or sends the next parts of an upload and counts them.
    private func step(_ task: Replica.BlobTask, _ blobs: CloudBlobs) async throws {
        guard task.action == .upload else {
            try await blobs.delete(task.blob, parts: task.parts)
            return try await replica.finish(task)
        }
        guard task.done < task.parts, task.size <= CloudBlobs.sizeLimit, let layout = try await replica.layout(of: task.blob),
            layout.parts == task.parts, let source = try await source(of: task, layout, blobs)
        else {
            // There is nothing to send from here: the clip has changed, or the data is not on this device.
            return try await replica.finish(task)
        }
        // The parts of this step: those to send, and before and between them those that iCloud has already.
        let present = if case .older(_, let present) = source { present } else { Set<Int>() }
        var indices = task.done..<task.done
        var sending: [Int] = []
        while indices.upperBound < task.parts, sending.count < Self.partsInFlight {
            if !present.contains(indices.upperBound) { sending.append(indices.upperBound) }
            indices = indices.lowerBound..<indices.upperBound + 1
        }
        var parts: [Int: Data] = [:]
        for index in sending {
            let part: Data? = switch source {
            case .original(let reader): try reader.read(layout.range(of: index))
            case .older(let places, _): try await Self.part(index, of: task.blob, from: places)
            }
            // Not even iCloud has it.
            guard let part else { return try await replica.finish(task) }
            parts[index] = part
        }
        let results = await withTaskGroup(of: (Int, Result<Void, any Error>).self) { group in
            for (index, part) in parts {
                group.addTask {
                    do { return (index, .success(try await blobs.upload(part, part: index, of: task.blob, parts: task.parts))) } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var results: [Int: Result<Void, any Error>] = [:]
            for await (index, result) in group { results[index] = result }
            return results
        }
        let saved = indices.prefix { present.contains($0) || (try? results[$0]?.get()) != nil }.count
        if saved > 0, let counted = try await replica.saved(task, through: task.done + saved), counted.done == counted.parts {
            try await replica.finish(counted)
        }
        if saved < indices.count, case .failure(let error) = results[task.done + saved] { throw error }
    }

    /// Where the parts of an upload come from.
    private enum Source {
        case original(OriginalReader)
        /// iCloud has the parts under another suite or key, and this device does not have the original. The parts in
        /// `present` are there as they should be.
        case older([CloudBlobs], present: Set<Int>)
    }

    /// One part at a time, so that no whole original is in memory.
    private static func part(_ index: Int, of blob: Replica.Blob, from places: [CloudBlobs]) async throws -> Data? {
        for place in places {
            if let part = try await place.part(index, of: blob) { return part }
        }
        return nil
    }

    private func source(of task: Replica.BlobTask, _ layout: Clip.Blob, _ blobs: CloudBlobs) async throws -> Source? {
        if let original = try await original(task.blob.id), try original.size() == layout.size {
            return .original(try OriginalReader(original))
        }
        // When iCloud has every part as it should be, there is nothing to do.
        let present = try await blobs.present(task.blob, parts: task.parts)
        guard present.count < task.parts else { return nil }
        return .older([blobs] + (try await oldKeys()).map { self.blobs(Sealer(key: $0)) }, present: present)
    }
}
