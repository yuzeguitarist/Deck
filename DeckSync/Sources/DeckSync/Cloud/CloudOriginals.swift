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

    /// Limits for the next request. The layout of a copy stays the same on every network and device.
    enum Network: Sendable {
        case offline, constrained, expensive, standard

        var isMetered: Bool { self == .expensive || self == .constrained }

        init(online: Bool, constrained: Bool, expensive: Bool) {
            if !online { self = .offline }
            else if constrained { self = .constrained }
            else if expensive { self = .expensive }
            else { self = .standard }
        }

        struct Budget: Sendable {
            let originals: Int
            let bytes: Int
            let parts: Int
            let documents: Int
            let interval: Duration
        }

        /// Let live documents through immediately. Start the backlog slowly until
        /// the returning path has held up, never exceeding its normal limits.
        func budget(sinceRecovery age: Duration?) -> Budget {
            let normal: (Int, Int, Int, Int) = switch self {
            case .offline: (0, 0, 0, 0)
            case .constrained: (1, 0, 1, 32)
            case .expensive: (2, 256 * 1024, 1, 64)
            case .standard: (16, 2 * 1024 * 1024, 2, .max)
            }
            let (originals, bytes, parts, documents) = normal
            guard self != .offline, let age, age < .seconds(3) else {
                return Budget(originals: originals, bytes: bytes, parts: parts, documents: documents, interval: .zero)
            }
            if age < .seconds(1) {
                return Budget(originals: min(originals, 4), bytes: min(bytes, 64 * 1024), parts: 1,
                              documents: 16, interval: .milliseconds(150))
            }
            return Budget(originals: min(originals, 8), bytes: min(bytes, 512 * 1024), parts: 1,
                          documents: min(documents, 64), interval: .milliseconds(75))
        }
    }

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
    private var moving: Task<Void, Never>?
    private var retrying: Task<Void, Never>?
    private var checking: Task<Void, Never>?
    private var resettingChecks = 0
    private var network: Network?
    private var recovered: ContinuousClock.Instant?
    private var lastBatch: ContinuousClock.Instant?
    var budget: Network.Budget { policy.budget(sinceRecovery: recovered?.duration(to: .now)) }
    var documentLimit: Int { network == nil ? 16 : budget.documents }
    private var batchRejected = false
    /// Only two parts can be in flight. If the second won, remember to check its
    /// record on retry. The durable count still ends at the first missing part.
    private var savedAhead: Set<Replica.BlobTask> = []
    private var policy: Network { network ?? .offline }
    /// Grows when the link stops, so that what was begun before does not count.
    private var generation = 0
    /// File stamps already verified against their clip's digest, so multi-part uploads hash each file once.
    private var verifiedSources: [Replica.Blob: Original.FileStamp] = [:]
    /// Monotonic counter per clip id bumped by `originalAvailable` so an in-flight `step` cannot miss a wakeup.
    private var availability: [String: UInt64] = [:]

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
        for task in [moving, retrying, checking] { task?.cancel() }
        (moving, retrying, checking) = (nil, nil, nil)
        network = nil
        (recovered, lastBatch) = (nil, nil)
        batchRejected = false
        savedAhead.removeAll()
        refusals = Refusals()
        verifiedSources = [:]
        availability = [:]
        wants = false
        generation += 1
    }

    /// Tries again what iCloud refused.
    func retry() {
        refusals.retry()
    }

    /// Re-queues a deferred upload once the original is present on this device.
    func originalAvailable(_ id: String) async {
        availability[id, default: 0] += 1
        guard (try? await replica.promoteMissingBlob(id)) == true else { return }
        await report(.wantsToMove)
    }

    /// Re-checks deferred missing-source uploads locally (no network I/O) and promotes any that now exist.
    func retryMissing() async {
        guard let ids = try? await replica.missingBlobIDs(), !ids.isEmpty else { return }
        var promoted = false
        for id in ids {
            guard !Task.isCancelled else { return }
            guard let blob = try? await replica.blob(of: id), let layout = try? await replica.layout(of: blob),
                (try? await verifiedReader(for: blob, layout: layout)) != nil
            else { continue }
            if (try? await replica.promoteMissingBlob(id)) == true { promoted = true }
        }
        if promoted { await report(.wantsToMove) }
    }

    // MARK: Downloads

    /// See `CloudLink.blob(_:progress:)`.
    func blob(_ id: String, progress: @escaping @Sendable (Double) -> Void) async throws -> URL? {
        guard let blob = try await replica.blob(of: id), let layout = try await replica.layout(of: blob), layout.parts > 0,
            layout.size <= CloudBlobs.sizeLimit
        else { return nil }
        await partials.sweep(replica)
        let file = try partials.file(for: blob, .cloud, digest: layout.digest)
        defer { partials.keepPrefix(file, of: blob, layout: layout) }
        let size = Double(layout.size)
        var resumed = layout.digest != nil && partials.length(file) >= layout.part
        // The key may change while it waits.
        while let sealer = await currentSealer() {
            let blobs = blobs(sealer)
            do {
                if try await blobs.download(blob, layout, into: file, progress: { progress(Double($0) / size) }) {
                    partials.complete(file, of: blob)
                    return file
                }
            } catch SealError.rejected where resumed && !FileManager.default.fileExists(atPath: file.path) {
                // Only a failed whole-file digest discards the prefix. Try once with iCloud alone.
                resumed = false
                try Task.checkCancellation()
                continue
            }
            // What counts is when the other device saved a part: the last one that the file has, or one after it. The
            // file itself changes whenever it is read.
            let length = partials.length(file)
            let have = min(length / layout.part, layout.parts)
            guard let last = try await blobs.lastSaved(blob, missing: have, parts: layout.parts),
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
        // A background wake can reach here before the monitor gives the first path.
        let mine = generation
        let deadline = ContinuousClock.now + .seconds(2)
        while network == nil, mine == generation, !Task.isCancelled, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard mine == generation, !Task.isCancelled else { return }
        move()
        while moving != nil, mine == generation, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
    }

    func setNetwork(_ network: Network) {
        if self.network == .offline, network != .offline {
            recovered = .now
            lastBatch = recovered
        }
        self.network = network
    }

    func progress() async throws -> (count: Int, moving: Int, waiting: Int) {
        let progress = try await replica.blobProgress(upTo: largeData)
        if policy == .constrained { return progress }
        return (progress.count, progress.moving + progress.waiting, 0)
    }

    /// Send the newest copy first, so a new picture goes before the next parts of a long video.
    func move() {
        wants = true
        guard moving == nil, policy != .offline else { return }
        moving = Task {
            defer {
                if !Task.isCancelled {
                    moving = nil
                    waitForRefused()
                }
            }
            var pagedDelete: Replica.Blob?
            while wants, !Task.isCancelled {
                wants = false
                while let tasks = await nextTasks(after: pagedDelete), let first = tasks.first {
                    let path = policy
                    let interval = budget.interval
                    if let lastBatch, interval > .zero {
                        try? await Task.sleep(until: lastBatch + interval, tolerance: .milliseconds(15))
                        guard !Task.isCancelled, path == policy, lastBatch == self.lastBatch else { continue }
                    }
                    guard await verified(), let sealer = await currentSealer(), !Task.isCancelled else { return }
                    guard path == policy else { continue }
                    lastBatch = .now
                    let blobs = blobs(sealer)
                    do {
                        if tasks.count > 1, await sendTogether(tasks, blobs, path) { continue }
                        guard path == policy, !Task.isCancelled else { continue }
                        guard try await step(first, blobs, path, pagedDelete: &pagedDelete) else { continue }
                        guard !Task.isCancelled else { return }
                        refusals.accept(first.blob.id)
                        await report(.progress(hasNoRoom: refusals.hasNoRoom))
                    } catch {
                        guard !Task.isCancelled else { return }
                        Self.refuse(error, of: first, in: &refusals)
                        await report(.failed(error, hasNoRoom: refusals.hasNoRoom))
                    }
                }
            }
        }
    }

    /// Only local, single-part originals can share a request. Leave a missing original to the usual recovery
    /// path, which also looks under previous keys.
    private func sendTogether(_ tasks: [Replica.BlobTask], _ blobs: CloudBlobs, _ path: Network) async -> Bool {
        var data: [Replica.Blob: Data] = [:]
        for task in tasks {
            guard !Task.isCancelled, path == policy else { return true }
            guard let layout = try? await replica.layout(of: task.blob), layout.parts == 1, layout.size == task.size,
                let reader = try? await verifiedReader(for: task.blob, layout: layout),
                let bytes = try? reader.read(0..<task.size)
            else { break }
            data[task.blob] = bytes
        }
        guard !data.isEmpty else { return false }
        guard !Task.isCancelled, path == policy else { return true }
        let results = await blobs.upload(data)
        var failures: [(Replica.BlobTask, any Error)] = []
        for task in tasks.prefix(data.count) {
            guard !Task.isCancelled else { return true }
            do {
                guard let result = results[task.blob] else { throw CKError(.internalError) }
                try result.get()
                if let counted = try await replica.saved(task, through: 1) {
                    verifiedSources.removeValue(forKey: task.blob)
                    try await replica.finish(counted)
                }
                guard !Task.isCancelled else { return true }
                refusals.accept(task.blob.id)
            } catch {
                failures.append((task, error))
            }
        }
        guard !Task.isCancelled else { return true }
        // Apply refusals last so a sibling's success cannot clear a quota or rate limit.
        var problem: (any Error)?
        for (task, error) in failures {
            let code = (error as? CKError)?.code
            if code == .limitExceeded, data.count > 1 {
                batchRejected = true
                continue
            }
            Self.refuse(error, of: task, in: &refusals)
            // A sibling failed. Retry this record, but report the actual cause if CloudKit returned one.
            if code == .batchRequestFailed, data.count > 1 { continue }
            if let problem, Self.holdsForAll(problem) { continue }
            if problem == nil || code == .quotaExceeded || Self.holdsForAll(error) { problem = error }
        }
        if failures.count < data.count || problem == nil { await report(.progress(hasNoRoom: refusals.hasNoRoom)) }
        if let problem, !Task.isCancelled { await report(.failed(problem, hasNoRoom: refusals.hasNoRoom)) }
        return true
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
            let delay = (error as? CKError)?.retryAfterSeconds
            refusals.refuseAll(after: delay.map { .seconds($0) }, at: now)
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

    private func nextTasks(after pagedDelete: Replica.Blob?) async -> [Replica.BlobTask]? {
        guard !Task.isCancelled, policy != .offline, !refusals.holdsAll() else { return nil }
        var limit = refusals.count + 16
        while let tasks = try? await replica.blobTasks(limit: limit) {
            guard !Task.isCancelled, policy != .offline else { return nil }
            let limits = budget
            var selected: [Replica.BlobTask] = []
            var budget = limits.bytes
            for task in tasks where mayMove(task) {
                // One page of legacy deletes per move. Other work can still pass it.
                if task.action == .delete, let pagedDelete, task.blob == pagedDelete || task.parts > Clip.Blob.partCounts.upperBound { continue }
                guard !batchRejected, !refusals.repeatedlyRefused(task.blob.id), task.action == .upload,
                    task.parts == 1, task.done == 0, task.size > 0, task.size <= budget
                else {
                    if selected.isEmpty { return [task] }
                    break
                }
                selected.append(task)
                budget -= task.size
                if selected.count == limits.originals { break }
            }
            if !selected.isEmpty { return selected }
            guard tasks.count == limit else { return nil }
            limit *= 4
        }
        return nil
    }

    private func mayMove(_ task: Replica.BlobTask) -> Bool {
        guard !refusals.holdsBack(task.blob.id) else { return false }
        guard task.action == .upload else { return true }
        // A live copy from an older Deck can have a layout this version no longer reads.
        guard task.parts <= Clip.Blob.partCounts.upperBound else { return false }
        return !refusals.holdsBack(size: task.size) && (policy != .constrained || task.size <= largeData)
    }

    /// A nearby clip may precede the saved cursor. Retire the old task before clearing its place.
    func invalidateCheck() async throws {
        checking?.cancel()
        checking = nil
        resettingChecks += 1
        defer { resettingChecks -= 1 }
        try await replica.setBlobCheck(after: nil, complete: false)
    }

    /// A replica that was made anew knows the clips of this device from iCloud and not which of their originals had
    /// not been sent.
    func check() {
        guard checking == nil, resettingChecks == 0, network != .offline else { return }
        checking = Task {
            defer { if !Task.isCancelled { checking = nil } }
            do {
                guard let sealer = await currentSealer(), try await replica.state(CloudLink.StateKey.checkedBlobs) == nil else { return }
                // A checkpoint from the old sequence scan has no stable position. Restart it once.
                let saved = try await replica.state(CloudLink.StateKey.checkingBlobs)
                var cursor = saved.flatMap { try? JSONDecoder().decode(String.self, from: $0) }
                // Each page fits one metadata request. Resume on the next pull when the path's budget runs out.
                for _ in 0..<max(1, budget.originals) {
                    guard !Task.isCancelled, network != .offline else { return }
                    let page = try await replica.blobPage(after: cursor, limit: min(documentLimit, 200))
                    let missing = try await blobs(sealer).missing(page.copies)
                    guard !Task.isCancelled, network != .offline else { return }
                    if !missing.isEmpty {
                        try await replica.sendAgain(missing)
                        await report(.wantsToMove)
                    }
                    cursor = page.last
                    if cursor == nil { break }
                }
                try await replica.setBlobCheck(after: cursor, complete: cursor == nil)
            } catch {
                guard !Task.isCancelled else { return }
                await report(.failed(error, hasNoRoom: refusals.hasNoRoom))
            }
        }
    }

    /// Deletes or sends the next parts of a copy.
    private func step(_ task: Replica.BlobTask, _ blobs: CloudBlobs, _ path: Network, pagedDelete: inout Replica.Blob?) async throws -> Bool {
        guard task.action == .upload else {
            if (1...CloudBlobs.sizeLimit).contains(task.size) {
                let limit = Clip.Blob.partCounts.upperBound
                if task.parts > limit, task.parts <= (task.size - 1) / Clip.Blob.partSizes.lowerBound + 1 {
                    // Older versions queued more than one request. Keep the remaining prefix resumable.
                    pagedDelete = task.blob
                    let remaining = task.parts - limit
                    try await blobs.delete(task.blob, parts: task.parts, from: remaining)
                    try await replica.deletedSuffix(of: task, remaining: remaining)
                    return true
                }
                try await blobs.delete(task.blob, parts: task.parts)
            }
            try await replica.finish(task)
            return true
        }
        guard task.done < task.parts, task.size <= CloudBlobs.sizeLimit, let layout = try await replica.layout(of: task.blob),
            layout.parts == task.parts
        else {
            // The clip has changed or its layout is not uploadable here.
            verifiedSources.removeValue(forKey: task.blob)
            try await replica.finish(task)
            return true
        }
        let mark = availability[task.blob.id, default: 0]
        let source = try await source(of: task, layout, blobs)
        switch source {
        case .complete:
            verifiedSources.removeValue(forKey: task.blob)
            try await replica.finish(task)
            return true
        case .missing:
            return try await deferOrRetry(task, mark: mark)
        case .original, .older:
            break
        }
        // The parts of this step: those to send, and before and between them those that iCloud has already.
        var present = if case .older(_, let current, _) = source { current } else { Set<Int>() }
        if case .original = source, savedAhead.contains(task) {
            if try await blobs.hasCurrentPart(task.done + 1, of: task.blob) {
                present.insert(task.done + 1)
            } else {
                savedAhead.remove(task)
            }
        }
        var indices = task.done..<task.done
        var sending: [Int] = []
        let partLimit = budget.parts
        while indices.upperBound < task.parts {
            if !present.contains(indices.upperBound) {
                guard sending.count < partLimit else { break }
                sending.append(indices.upperBound)
            }
            indices = indices.lowerBound..<indices.upperBound + 1
        }
        var parts: [Int: Data] = [:]
        for index in sending {
            let part: Data? = switch source {
            case .original(let reader): try reader.read(layout.range(of: index))
            case .older(let older, _, let outdated):
                try await Self.part(index, of: task.blob, from: outdated.contains(index) ? [blobs] + older : older)
            case .complete, .missing: nil
            }
            // Neither this device nor iCloud has the remaining part yet; defer instead of marking sent.
            guard let part else {
                return try await deferOrRetry(task, mark: mark)
            }
            parts[index] = part
        }
        try Task.checkCancellation()
        guard path == policy else { return false }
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
        try Task.checkCancellation()
        let saved = indices.prefix { present.contains($0) || (try? results[$0]?.get()) != nil }.count
        if saved > 0 {
            savedAhead.remove(task)
        } else if case .original = source, case .success = results[task.done + 1], savedAhead.count < 64 {
            savedAhead.insert(task)
        }
        if saved > 0, let counted = try await replica.saved(task, through: task.done + saved), counted.done == counted.parts {
            verifiedSources.removeValue(forKey: task.blob)
            try await replica.finish(counted)
        }
        // A later part can carry a longer server delay even if the first part failed.
        if saved < indices.count {
            let errors = sending.compactMap { index -> (any Error)? in
                if case .failure(let error) = results[index] { return error }
                return nil
            }
            let global = errors.filter(Self.holdsForAll).max {
                (($0 as? CKError)?.retryAfterSeconds ?? 0) < (($1 as? CKError)?.retryAfterSeconds ?? 0)
            }
            if let error = global ?? errors.first { throw error }
        }
        return true
    }

    /// Where the parts of an upload come from.
    private enum Source {
        case complete
        case missing
        case original(OriginalReader)
        /// With no local original, look under earlier keys. Only outdated parts also need a read under the current key.
        case older([CloudBlobs], current: Set<Int>, outdated: Set<Int>)
    }

    /// One part at a time, so that no whole original is in memory.
    private static func part(_ index: Int, of blob: Replica.Blob, from places: [CloudBlobs]) async throws -> Data? {
        for place in places {
            if let part = try await place.part(index, of: blob) { return part }
        }
        return nil
    }

    /// Defers an upload unless `originalAvailable` arrived while this step was checking or deferring.
    private func deferOrRetry(_ task: Replica.BlobTask, mark: UInt64) async throws -> Bool {
        verifiedSources.removeValue(forKey: task.blob)
        if availability[task.blob.id, default: 0] != mark { return false }
        try await replica.deferMissing(task)
        if availability[task.blob.id, default: 0] != mark {
            _ = try? await replica.promoteMissingBlob(task.blob.id)
            return false
        }
        return true
    }

    private func verifiedReader(for blob: Replica.Blob, layout: Clip.Blob) async throws -> OriginalReader? {
        guard let original = try await original(blob.id) else { return nil }
        enum Check { case ready(OriginalReader), wrongSize, needsHash }
        let check: Check = try {
            let reader = try OriginalReader(original)
            guard reader.size == layout.size else { return .wrongSize }
            guard layout.digest != nil else { return .ready(reader) }
            if let stamp = reader.fileStamp, verifiedSources[blob] == stamp { return .ready(reader) }
            return .needsHash
        }()
        switch check {
        case .ready(let reader): return reader
        case .wrongSize: return nil
        case .needsHash: break
        }
        guard let expected = layout.digest else { return nil }
        guard case .matched(let stamp) = try await Original.verifyDigest(of: original, expectedSize: layout.size, expected: expected) else {
            verifiedSources.removeValue(forKey: blob)
            return nil
        }
        let reopened = try OriginalReader(original)
        guard reopened.size == layout.size, reopened.fileStamp == stamp else {
            verifiedSources.removeValue(forKey: blob)
            return nil
        }
        if let stamp {
            if verifiedSources.count >= 256 { verifiedSources.removeAll(keepingCapacity: true) }
            verifiedSources[blob] = stamp
        }
        return reopened
    }

    private func source(of task: Replica.BlobTask, _ layout: Clip.Blob, _ blobs: CloudBlobs) async throws -> Source {
        if let reader = try await verifiedReader(for: task.blob, layout: layout) {
            return .original(reader)
        }
        // When iCloud has every part as it should be, there is nothing to do.
        let present = try await blobs.present(task.blob, parts: task.parts)
        guard present.current.count < task.parts else { return .complete }
        let older = try await oldKeys().map { self.blobs(Sealer(key: $0)) }
        if older.isEmpty && present.outdated.isEmpty { return .missing }
        return .older(older, current: present.current, outdated: present.outdated)
    }
}
