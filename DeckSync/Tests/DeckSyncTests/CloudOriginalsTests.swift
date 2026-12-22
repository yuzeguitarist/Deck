// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import Foundation
import Testing

@testable import DeckSync

/// What `CloudLink` does with originals, on the real replica, with the zones of parts in memory.
@Suite(.timeLimit(.minutes(1)))
struct CloudOriginalsTests {
    @Test(arguments: [false, true])
    func unreadableLiveUploadsNeverBecomeDeletes(reset: Bool) async throws {
        let data = Data(repeating: 1, count: 201 * 1024)
        let place = try await Place(holds: ["other": data])
        try await place.copy("other", size: data.count, part: data.count)
        try await place.copy("old", size: data.count, part: 1024)
        let key = DocumentKey(.clip, "old")
        let document = try #require(try await place.replica.document(key))
        let stamp = try #require(document.field(Clip.Field.content)?.stamp)
        let blob = Replica.Blob(id: key.id, stamp: stamp)
        _ = try await place.replica.read { database in
            try database.run(
                "INSERT INTO sync_blobs(id, time, device, action, parts, size, done) VALUES(?, ?, ?, 1, 201, ?, 2)",
                key.id, Int(stamp.time), Int(stamp.device), data.count)
        }
        let cloud = CloudBlobs(store: place.store, sealer: place.sealer)
        for index in 0..<2 { try await cloud.upload(data.prefix(1024), part: index, of: blob, parts: 201) }
        if reset { try await place.replica.forgetCloud() }
        await place.originals.moveAll()
        #expect(await place.store.deletionRequests.isEmpty)
        #expect(await place.store.names.contains(place.sealer.name(of: blob, part: 1)))
        let pending = try await place.replica.blobTasks()
        #expect(pending == [.init(blob: blob, action: .upload, parts: 201, done: reset ? 0 : 2, size: data.count, round: reset ? 1 : 0)])
        #expect(try await place.download("other") == data)
    }

    @Test(arguments: [201, 401])
    func legacyDeletesResumeOnePagePerMove(parts: Int) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "DeckSyncTests \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "replica.sqlite").path
        let sealer = Sealer(key: VaultKey())
        let store = MemoryBlobStore()
        do {
            let database = try Database(path: path)
            try Replica.createTables(database)
            // A buried upload used to keep its upload count even when it became a delete.
            try database.run(
                """
                INSERT INTO sync_blobs(id, time, device, action, parts, size, done) VALUES
                    ('impossible', 4, 1, 2, 9223372036854775807, 2000000000, 0),
                    ('too-small', 3, 1, 2, 201, 204800, 0),
                    ('old', 2, 1, 2, ?, ?, ?),
                    ('other', 1, 1, 2, 1, 1, 0)
                """, parts, parts * 1024, parts == 201 ? 0 : parts)
        }
        let blob = Replica.Blob(id: "old", stamp: Stamp(time: 2, device: 1))
        let names = (0..<parts).map { sealer.name(of: blob, part: $0) }
        let file = folder.appending(path: "part")
        try Data([1]).write(to: file)
        for name in names { try await store.save(name, file: file, suite: sealer.suite) }

        func move() async throws -> [Replica.BlobTask] {
            let replica = try Replica(path: path, device: 1)
            let originals = CloudOriginals(
                replica: replica, original: { _ in nil }, partials: Partials(folder: folder),
                stores: { _ in store }, sealer: { sealer }, verified: { true }, oldKeys: { [] })
            await originals.setNetwork(.standard)
            await originals.moveAll()
            return try await replica.blobTasks()
        }
        let pending = try await move()
        #expect(pending.map(\.blob) == [blob])
        #expect(pending.map(\.parts) == [parts - 200])
        #expect(await store.deletionRequests == [200, 1])
        #expect(await store.names == Set(names.dropLast(200)))
        if parts == 401 {
            #expect(try await move().map(\.parts) == [1])
            #expect(await store.deletionRequests == [200, 1, 200])
            #expect(await store.names == [names[0]])
        }
        #expect(try await move().isEmpty)
        #expect(await store.names.isEmpty)
    }

    @Test func rebuildingChecksOriginalsInBoundedPages() async throws {
        let place = try await Place()
        for i in 0..<90 { try await place.copy("clip-\(i)", size: 12 * 1024) }
        await place.originals.check()
        try #require(try await eventually { try await place.replica.state(CloudLink.StateKey.checkedBlobs) != nil })
        let requests = await place.store.suiteRequests
        #expect(requests.max() ?? 0 <= 200)
        #expect(requests.reduce(0, +) == 90 * 12)
        #expect(try await place.replica.blobTasks().count == 90)
    }

    @Test func constrainedRecoveryStopsAndResumesWithoutCheckingTheSameParts() async throws {
        let place = try await Place()
        await place.originals.setNetwork(.constrained)
        for i in 0..<18 { try await place.copy("clip-\(i)", size: 12 * 1024) }
        await place.originals.check()
        try #require(try await eventually {
            let done = try await place.replica.state(CloudLink.StateKey.checkedBlobs)
            return try await place.replica.state("cloud.checking-blobs") != nil || done != nil
        })
        #expect(try await place.replica.state(CloudLink.StateKey.checkedBlobs) == nil)
        #expect(await place.store.suiteRequests == [192])
        await place.originals.stop()
        await place.originals.setNetwork(.standard)
        await place.originals.check()
        try #require(try await eventually { try await place.replica.state(CloudLink.StateKey.checkedBlobs) != nil })
        #expect(await place.store.suiteRequests == [192, 24])
    }

    @Test func renamingAnUncheckedClipDoesNotSkipItsOriginal() async throws {
        let place = try await Place()
        await place.originals.setNetwork(.constrained)
        for i in 0..<17 { try await place.copy(String(format: "clip-%02d", i), size: 12 * 1024) }
        try await place.receive("clip-17")
        await place.originals.check()
        try #require(try await eventually { try await place.replica.state(CloudLink.StateKey.checkingBlobs) != nil })
        await place.originals.stop()
        try await place.replica.edit { try $0.rename(DocumentKey(.clip, "clip-17"), to: "Renamed") }
        try #require(try await !place.replica.blobTasks().contains { $0.blob.id == "clip-17" })
        await place.originals.setNetwork(.standard)
        await place.originals.check()
        try #require(try await eventually { try await place.replica.state(CloudLink.StateKey.checkedBlobs) != nil })
        #expect(await place.store.suiteRequests == [192, 24])
        #expect(try await place.replica.blobTasks().contains { $0.blob.id == "clip-17" })
    }

    @Test(arguments: [1, 18])
    func aLateCopyInvalidatesAnInFlightPage(count: Int) async throws {
        let place = try await Place()
        await place.originals.setNetwork(.constrained)
        for i in 0..<count { try await place.copy("clip-\(i)", size: 12 * 1024) }
        // The pending request would write either the completion flag or a partial checkpoint.
        await place.store.onNextSuites {
            try await Task {
                try await place.receive("before")
                try await place.originals.invalidateCheck()
                await place.originals.check()
            }.value
        }
        await place.originals.check()
        try #require(try await eventually {
            let done = try await place.replica.state(CloudLink.StateKey.checkedBlobs)
            return try await place.replica.state(CloudLink.StateKey.checkingBlobs) != nil || done != nil
        })
        await place.originals.stop()
        await place.originals.setNetwork(.standard)
        await place.originals.check()
        try #require(try await eventually { try await place.replica.state(CloudLink.StateKey.checkedBlobs) != nil })
        #expect(try await place.replica.blobTasks().contains { $0.blob.id == "before" })
    }

    /// What the link was told.
    private actor Events {
        private(set) var all: [CloudOriginals.Event] = []
        func add(_ event: CloudOriginals.Event) { all.append(event) }

        var failures: Int { all.filter { if case .failed = $0 { true } else { false } }.count }
        var codes: [CKError.Code] {
            all.compactMap { if case .failed(let error as CKError, _) = $0 { error.code } else { nil } }
        }
        var steps: Int { all.filter { if case .progress = $0 { true } else { false } }.count }
        var wishes: Int { all.filter { if case .wantsToMove = $0 { true } else { false } }.count }
    }

    /// What the link knows of the account and the key. A look takes a moment, and holds until the test ends.
    private actor Looks {
        private(set) var asked = 0
        private var isFresh: Bool
        private let keyCounts: Bool

        init(isFresh: Bool, keyCounts: Bool) {
            (self.isFresh, self.keyCounts) = (isFresh, keyCounts)
        }

        func verified() async -> Bool {
            guard !isFresh else { return true }
            asked += 1
            try? await Task.sleep(for: .milliseconds(50))
            isFresh = keyCounts
            return isFresh
        }
    }

    /// One device, and the parts in iCloud under the key that counts and under one that counted before.
    private final class Place: Sendable {
        let replica: Replica
        let sealer = Sealer(key: VaultKey())
        let old = Sealer(key: VaultKey())
        let store = MemoryBlobStore()
        let oldStore = MemoryBlobStore()
        let partials: Partials
        let events = Events()
        let looks: Looks
        let originals: CloudOriginals

        /// - Parameters:
        ///   - holds: The originals that this device has.
        ///   - isVerified: Whether the link has looked at the account and the key a short while ago.
        ///   - keyCounts: What a look at them finds.
        init(
            holds: [String: Data] = [:], largeData: Int = CloudOriginals.largeData, patience: Duration = .milliseconds(10),
            isVerified: Bool = true, keyCounts: Bool = true
        ) async throws {
            replica = try Replica(path: ":memory:", device: 1)
            try await replica.adopt(sealer)
            partials = Partials(folder: FileManager.default.temporaryDirectory.appending(path: "DeckSyncTests \(UUID().uuidString)"))
            let looks = Looks(isFresh: isVerified, keyCounts: keyCounts)
            self.looks = looks
            let (sealer, old, store, oldStore, events) = (sealer, old, store, oldStore, events)
            originals = CloudOriginals(
                replica: replica, original: { holds[$0].map(Original.data) }, partials: partials,
                stores: { $0 == old.key.id ? oldStore : store }, sealer: { sealer }, verified: { await looks.verified() },
                oldKeys: { [old.key] }, report: { await events.add($0) }, largeData: largeData, patience: patience)
            await originals.setNetwork(.standard)
        }

        deinit { try? FileManager.default.removeItem(at: partials.folder) }

        /// A copy of a clip on this device, in parts of 1 KB by default.
        func copy(_ id: String, size: Int, at date: Date = Date(), part: Int = 1024) async throws {
            let content = Clip.Content(kind: .image, type: "public.png", text: "", length: size, blob: .init(size: size, part: part))
            try await replica.edit(at: date) { try $0.write(Clip(id: id, content: content, used: date), copied: true) }
        }

        /// A nearby document has no upload task until the check finds its original missing.
        func receive(_ id: String) async throws {
            let sender = try Replica(path: ":memory:", device: 2)
            let content = Clip.Content(kind: .image, type: "public.png", text: "", length: 12288, blob: .init(size: 12288, part: 1024))
            try await sender.edit { try $0.write(Clip(id: id, content: content, used: Date()), copied: true) }
            let key = DocumentKey(.clip, id)
            let document = try #require(try await sender.document(key))
            try await replica.receive([(key, document)])
        }

        func blob(_ id: String) async throws -> Replica.Blob { try #require(try await replica.blob(of: id)) }

        /// Saves parts of a copy as another device does, under the key that counts or under the old one.
        func put(_ data: Data, of id: String, parts: some Sequence<Int>, isOld: Bool = false) async throws {
            let blob = try await blob(id)
            let layout = try #require(try await replica.layout(of: blob))
            let place = CloudBlobs(store: isOld ? oldStore : store, sealer: isOld ? old : sealer)
            for index in parts { try await place.upload(data.subdata(in: layout.range(of: index)), part: index, of: blob, parts: layout.parts) }
        }

        func names(of id: String, parts: Int) async throws -> [String] {
            let blob = try await blob(id)
            return (0..<parts).map { sealer.name(of: blob, part: $0) }
        }

        /// What a reader gets from iCloud.
        func download(_ id: String) async throws -> Data? {
            guard let file = try await originals.blob(id, progress: { _ in }) else { return nil }
            defer { try? FileManager.default.removeItem(at: file) }
            return try Data(contentsOf: file)
        }
    }

    private static func bytes(_ count: Int, seed: Int) -> Data {
        var dice = Dice(seed)
        return Data((0..<count).map { _ in UInt8(truncatingIfNeeded: dice.next()) })
    }

    @Test func smallOriginalsShareRequestsAndRemainReadableSeparately() async throws {
        let holds = Dictionary(uniqueKeysWithValues: (0..<64).map { (String($0), Self.bytes(512, seed: $0 + 1)) })
        let place = try await Place(holds: holds)
        for (id, data) in holds { try await place.copy(id, size: data.count) }
        await place.originals.moveAll()
        let requests = await place.store.requests
        #expect(requests.count == 4)
        #expect(requests == [16, 16, 16, 16])
        #expect(try await place.replica.blobTasks().isEmpty)
        for (id, data) in holds { #expect(try await place.download(id) == data) }
    }

    @Test func lowDataTakesPrecedenceOnEveryInterface() {
        for expensive in [true, false] {
            for constrained in [true, false] {
                #expect(CloudOriginals.Network(online: false, constrained: constrained, expensive: expensive) == .offline)
                let path = CloudOriginals.Network(online: true, constrained: constrained, expensive: expensive)
                #expect(path == (constrained ? .constrained : expensive ? .expensive : .standard))
            }
        }
    }

    /// Single-part originals with the same layout as copies in the app.
    private func copies(_ count: Int, size: Int = 512) async throws -> Place {
        let data = Data(repeating: 1, count: size)
        let place = try await Place(holds: Dictionary(uniqueKeysWithValues: (0..<count).map { (String($0), data) }))
        for index in 0..<count {
            try await place.copy(String(index), size: size, at: Date(timeIntervalSinceNow: Double(index - count)), part: Clip.Blob.partSize)
        }
        return place
    }

    @Test func theBudgetBoundsTheSumAndLargerOriginalsStillGoAlone() async throws {
        for (path, size, expected) in [(CloudOriginals.Network.standard, 1024 * 1024, [2, 1]), (.expensive, 128 * 1024, [2, 1]),
                                      (.expensive, 128 * 1024 + 1, [1, 1, 1]), (.constrained, 100, [1, 1, 1])] {
            let place = try await copies(3, size: size)
            await place.originals.setNetwork(path)
            await place.originals.moveAll()
            #expect(await place.store.requests == expected)
            #expect(await place.store.saves == 3)
        }
    }

    @Test func theNextRequestFollowsTheNewPathAndOnlyFailuresGoAgain() async throws {
        let place = try await copies(21)
        let refused = try await place.names(of: "20", parts: 1)[0]
        await place.store.failSaves([refused])
        await place.store.onNextBatch { await place.originals.setNetwork(.expensive) }
        await place.originals.moveAll()
        #expect(await place.store.requests == [16, 2, 2, 1])
        #expect(try await place.replica.blobTasks().map(\.blob.id) == ["20"])
        #expect(try await place.originals.progress() == (count: 1, moving: 512, waiting: 0))
        await place.store.failSaves([])
        await place.originals.retry()
        await place.originals.moveAll()
        #expect(await place.store.saves == 21)
        #expect(try await place.replica.blobTasks().isEmpty)
    }

    @Test func inFlightSuccessCountsOfflineAndNewWorkWaits() async throws {
        let place = try await copies(4)
        await place.originals.setNetwork(.expensive)
        await place.store.onNextBatch { await place.originals.setNetwork(.offline) }
        await place.originals.moveAll()
        await place.originals.moveAll()
        #expect(await place.store.requests == [2])
        #expect(try await place.originals.progress() == (count: 2, moving: 1024, waiting: 0))
        await place.originals.setNetwork(.standard)
        await place.originals.moveAll()
        #expect(await place.store.requests == [2, 2])
    }

    @Test func aPartialBatchRollbackKeepsTheSuccessesAndRetriesOnlyTheRest() async throws {
        let place = try await copies(9)
        var refused = Set<String>()
        for id in 3..<9 { refused.insert(try await place.names(of: String(id), parts: 1)[0]) }
        await place.store.failSaves(refused, with: .batchRequestFailed)
        await place.originals.moveAll()
        #expect(await place.events.failures == 0)
        #expect(await place.events.steps == 1)
        #expect(try await place.originals.progress() == (count: 6, moving: 3072, waiting: 0))
        await place.store.failSaves([])
        await place.originals.retry()
        await place.originals.moveAll()
        #expect(await place.store.requests == [9, 6])
        #expect(await place.store.saves == 9)
        #expect(try await place.replica.blobTasks().isEmpty)
    }

    @Test func aBatchRollbackCannotHideTheReasonForIt() async throws {
        let place = try await copies(3)
        await place.store.failSave(try await place.names(of: "2", parts: 1)[0], with: CKError(.batchRequestFailed))
        await place.store.failSave(try await place.names(of: "1", parts: 1)[0], with: CKError(.quotaExceeded))
        await place.originals.moveAll()
        #expect(await place.events.codes == [.quotaExceeded])
        #expect(try await place.replica.blobTasks().count == 2)
        await place.originals.stop()
    }

    @Test func repeatedRollbacksSplitTheBatchButSingleFailuresStillBackOff() async throws {
        let place = try await copies(2)
        await place.store.onNextBatch { throw CKError(.batchRequestFailed) }
        await place.originals.moveAll()
        await place.store.onNextBatch { throw CKError(.batchRequestFailed) }
        try await Task.sleep(for: Refusals.pause(1) + .milliseconds(50))
        await place.originals.moveAll()
        let name = try await place.names(of: "0", parts: 1)[0]
        await place.store.failSave(name, with: CKError(.batchRequestFailed))
        try await Task.sleep(for: Refusals.pause(2) + .milliseconds(50))
        await place.originals.moveAll()
        await place.originals.moveAll()
        #expect(await place.store.requests == [2, 2, 1, 1])
        #expect(await place.events.codes == [.batchRequestFailed])
        #expect(try await place.replica.blobTasks().map(\.blob.id) == ["0"])
        await place.originals.stop()
    }

    @Test func aWholeBatchLimitFallsBackToIndividualRequests() async throws {
        let place = try await copies(3)
        await place.store.onNextBatch { throw CKError(.limitExceeded) }
        await place.originals.moveAll()
        #expect(await place.store.requests == [3, 1, 1, 1])
        #expect(try await place.replica.blobTasks().isEmpty)
    }

    @Test func successDoesNotCancelAnotherOriginalsQuotaRefusal() async throws {
        let place = try await copies(17)
        await place.store.failSaves(Set(try await place.names(of: "16", parts: 1)), with: .quotaExceeded)
        await place.originals.moveAll()
        #expect(await place.store.requests == [16])
        #expect(try await place.originals.progress() == (count: 2, moving: 1024, waiting: 0))
        await place.store.failSaves([])
        await place.originals.retry()
        await place.originals.moveAll()
        #expect(await place.store.saves == 17)
    }

    @Test func aServerDelaySurvivesAChangeOfPathAndForegroundRetries() async throws {
        let place = try await copies(3)
        let error = CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 20.0])
        await place.store.onNextBatch { throw error }
        await place.originals.moveAll()
        await place.originals.setNetwork(.expensive)
        await place.originals.retry()
        await place.originals.moveAll()
        #expect(await place.store.requests == [3])
        #expect(try await place.replica.blobTasks().count == 3)
        let task = try #require(try await place.replica.blobTasks().first)
        var refused = Refusals()
        let now = Refusals.Instant.now
        CloudOriginals.refuse(error, of: task, in: &refused, at: now)
        CloudOriginals.refuse(CKError(.networkFailure), of: task, in: &refused, at: now)
        #expect(refused.next(after: now) == now + .seconds(20))
        #expect(!refused.holdsAll(at: now + .seconds(20)))
        await place.originals.stop()
    }

    @Test func theSecondPartCanAskForALongerPause() async throws {
        let place = try await Place(holds: ["file": Self.bytes(2048, seed: 1)])
        try await place.copy("file", size: 2048)
        let names = try await place.names(of: "file", parts: 2)
        await place.store.failSaves([names[0]])
        await place.store.failSave(names[1], with: CKError(.serviceUnavailable, userInfo: [CKErrorRetryAfterKey: 20.0]))
        await place.originals.moveAll()
        await place.originals.retry()
        await place.originals.moveAll()
        #expect(await place.store.requests == [1, 1])
        #expect(try await place.replica.blobTasks().map(\.done) == [0])
        await place.originals.stop()
    }

    @Test func aStoppedSessionCannotCountItsBatchAndTheNextWakeWaitsForAPath() async throws {
        let place = try await copies(3)
        await place.store.onNextBatch { await place.originals.stop() }
        await place.originals.moveAll()
        #expect(try await place.replica.blobTasks().count == 3)
        #expect(await place.events.steps == 0)
        let wake = Task { await place.originals.moveAll() }
        try await Task.sleep(for: .milliseconds(100))
        await place.originals.setNetwork(.expensive)
        await wake.value
        #expect(await place.store.requests == [3, 2, 1])
        #expect(try await place.replica.blobTasks().isEmpty)
    }

    @Test func aResetDuringTheBatchKeepsTheNewRoundPending() async throws {
        let place = try await copies(3)
        await place.store.onNextBatch {
            try await place.replica.forgetCloud()
            await place.originals.setNetwork(.offline)
        }
        await place.originals.moveAll()
        #expect(try await place.replica.blobTasks().count == 3)
        await place.originals.setNetwork(.standard)
        await place.originals.moveAll()
        #expect(await place.store.requests == [3, 3])
    }

    @Test func aDeletedCopyIsCleanedUpEvenWhenTheBatchSucceeds() async throws {
        let place = try await copies(3)
        let name = try await place.names(of: "1", parts: 1)[0]
        await place.store.onNextBatch {
            try await place.replica.edit { try $0.delete(DocumentKey(.clip, "1")) }
        }
        await place.originals.moveAll()
        #expect(!(await place.store.names.contains(name)))
        #expect(await place.store.names.count == 2)
        #expect(try await place.replica.blobTasks().isEmpty)
    }

    @Test func expensiveSendsOnePartAndLowDataUsesTheWholeSizeAfterAPart() async throws {
        let place = try await Place(holds: ["file": Self.bytes(3000, seed: 1)], largeData: 2000)
        try await place.copy("file", size: 3000)
        let names = try await place.names(of: "file", parts: 3)
        await place.originals.setNetwork(.expensive)
        await place.store.failSaves([names[1]])
        await place.originals.moveAll()
        #expect(await place.store.names == [names[0]])
        #expect(await place.store.requests == [1, 1])
        await place.originals.setNetwork(.constrained)
        await place.store.failSaves([])
        await place.originals.retry()
        await place.originals.moveAll()
        #expect(try await place.originals.progress() == (count: 1, moving: 0, waiting: 2000))
        #expect(await place.store.requests == [1, 1])
        await place.originals.setNetwork(.standard)
        await place.originals.moveAll()
        #expect(await place.store.saves == 3)
    }

    @Test func originalsUnderAnOldKeyBetweenTwoLocalCopiesStillMove() async throws {
        let data = Self.bytes(512, seed: 12)
        let place = try await Place(holds: ["a": data, "c": data])
        for id in ["a", "b", "c"] { try await place.copy(id, size: data.count) }
        try await place.put(data, of: "b", parts: [0], isOld: true)
        await place.originals.moveAll()
        #expect(await place.store.saves == 3)
        #expect(try await place.download("b") == data)
        #expect(try await place.replica.blobTasks().isEmpty)
    }

    @Test func theFirstCountCannotHideDeferredOriginalsOrOverrideAccountProblems() async throws {
        func status(_ previous: CloudStatus, _ bytes: (Int, Int)?) -> CloudStatus {
            CloudLink.status(
                documents: 0, bytes: bytes, resealing: nil, documentsHaveNoRoom: false,
                originalsHaveNoRoom: false, previous: previous)
        }
        #expect(status(.starting, nil) == .starting)
        let place = try await Place()
        let limit = CloudOriginals.largeData
        try await place.copy("large", size: limit + 1, part: Clip.Blob.partSize)
        await place.originals.setNetwork(.constrained)
        await place.originals.moveAll()
        let progress = try await place.originals.progress()
        #expect(status(.starting, (progress.moving, progress.waiting)) == .sending(0, bytes: 0, waiting: limit + 1))
        try await place.copy("exact", size: limit, part: Clip.Blob.partSize)
        #expect(try await place.originals.progress() == (count: 2, moving: limit, waiting: limit + 1))
        for problem in [CloudStatus.Problem.noAccount, .accountChanged, .dataDeleted] {
            #expect(status(.problem(problem), (100, 0)) == .problem(problem))
            #expect(status(.problem(problem), (0, 0)) == .problem(problem))
        }
    }

    /// Two parts go at once. Only those that iCloud took without a gap from the first one count, and the next step
    /// goes on after them.
    @Test(arguments: [false, true]) func twoPartsGoAtOnceAndOnlyAnUnbrokenRowCounts(lostPart: Bool) async throws {
        let data = Self.bytes(5000, seed: 1)
        let place = try await Place(holds: ["video": data])
        try await place.copy("video", size: 5000)
        let names = try await place.names(of: "video", parts: 5)

        await place.store.failSaves([names[0]])
        await place.originals.moveAll()
        #expect(await place.store.names == [names[1]])
        #expect(try await place.replica.blobTasks().map(\.done) == [0])

        // After the network changes, the second part need not cross it again.
        // Losing that record in the meantime must still cause a fresh upload.
        if lostPart { await place.store.delete([names[1]]) }
        await place.store.failSaves(lostPart ? [] : [names[1]])
        await place.originals.setNetwork(.expensive)
        await place.originals.retry()
        let before = await place.store.saves
        await place.originals.moveAll()
        #expect(await place.store.saves - before == (lostPart ? 5 : 4))
        #expect(await place.events.failures == 1)
        #expect(try await place.replica.blobTasks().isEmpty)
        try #require(await place.store.names == Set(names))
        #expect(try await place.download("video") == data)
    }

    @Test func aLaterFailureStillCountsTheFirstPart() async throws {
        let place = try await Place(holds: ["file": Self.bytes(2048, seed: 1)])
        try await place.copy("file", size: 2048)
        let names = try await place.names(of: "file", parts: 2)
        await place.store.failSaves([names[1]])
        await place.originals.moveAll()
        #expect(try await place.replica.blobTasks().map(\.done) == [1])
        await place.store.failSaves([])
        await place.originals.retry()
        await place.originals.moveAll()
        #expect(await place.store.saves == 2)
        #expect(try await place.replica.blobTasks().isEmpty)
    }

    @Test func recoveryNeverOverridesTheNewNetworksLimits() {
        let start = CloudOriginals.Network.standard.budget(sinceRecovery: .zero)
        #expect(start.originals == 4 && start.interval == .milliseconds(150))
        let next = CloudOriginals.Network.standard.budget(sinceRecovery: .seconds(1))
        #expect(next.originals == 8 && next.interval == .milliseconds(75))
        for path in [CloudOriginals.Network.standard, .expensive, .constrained, .offline] {
            let normal = path.budget(sinceRecovery: nil)
            for time in [Duration.zero, .seconds(1), .seconds(2), .seconds(3)] {
                let limit = path.budget(sinceRecovery: time)
                #expect(limit.originals <= normal.originals)
                #expect(limit.bytes <= normal.bytes)
                #expect(limit.parts <= normal.parts)
                #expect(limit.documents <= normal.documents)
                if time == .seconds(3) {
                    #expect(limit.interval == .zero)
                    #expect(limit.documents == normal.documents)
                    #expect(limit.parts == normal.parts)
                }
            }
        }
    }

    @Test func rebuildingAConnectionDrainsTheQueue() async throws {
        let place = try await copies(5)
        await place.originals.setNetwork(.offline)
        await place.originals.moveAll()
        #expect(await place.store.requests.isEmpty)
        await place.originals.setNetwork(.standard)
        await place.originals.moveAll()
        #expect(await place.store.requests.reduce(0, +) == 5)
        #expect(await place.store.saves == 5)
        #expect(try await place.replica.blobTasks().isEmpty)
    }

    /// A device that does not have the original takes its parts from the zone of an older key, one at a time, and
    /// seals them with the key that counts.
    @Test func partsOfAnOlderKeyAreSealedAgain() async throws {
        let data = Self.bytes(2600, seed: 2)
        let place = try await Place()
        try await place.copy("picture", size: 2600)
        try await place.put(data, of: "picture", parts: 0..<3, isOld: true)
        await place.originals.moveAll()
        #expect(await place.store.fetches == 0)
        #expect(await place.oldStore.fetches == 3)
        #expect(try await place.replica.blobTasks().isEmpty)
        #expect(await place.store.names == Set(try await place.names(of: "picture", parts: 3)))
        #expect(try await place.download("picture") == data)
    }

    /// Of the parts that come from an older key, those that iCloud has already under the key that counts, sealed with
    /// the suite of this device, are not sent again.
    @Test func partsThatAreThereAlreadyAreNotSealedAgain() async throws {
        let data = Self.bytes(4000, seed: 8)
        let place = try await Place()
        try await place.copy("picture", size: 4000)
        try await place.put(data, of: "picture", parts: 0..<4, isOld: true)
        try await place.put(data, of: "picture", parts: [1, 3])
        // Sealed with another suite: it goes again.
        var profile = CryptoProfile.make(usesEnclave: false)
        profile.storage = SuitePolicy(offered: [.storageChaCha], accepted: [.storageAES])
        let blob = try await place.blob("picture")
        try await CloudBlobs(store: place.store, sealer: Sealer(key: place.sealer.key, profile: profile))
            .upload(data.subdata(in: 2048..<3072), part: 2, of: blob, parts: 4)
        let before = await place.store.saves
        await place.originals.moveAll()
        #expect(await place.store.saves - before == 2)
        #expect(await place.store.fetches == 1)
        #expect(try await place.replica.blobTasks().isEmpty)
        #expect(try await place.download("picture") == data)
    }

    /// An upload ends without sending anything when neither this device nor iCloud has the data, and when iCloud has
    /// all of it already.
    @Test func anUploadWithNothingToSendEndsAtOnce() async throws {
        let data = Self.bytes(2600, seed: 3)
        let place = try await Place()
        try await place.copy("gone", size: 2600, at: Date(timeIntervalSinceNow: -2))
        try await place.copy("there", size: 2600, at: Date(timeIntervalSinceNow: -1))
        try await place.put(data, of: "there", parts: 0..<3)
        await place.originals.moveAll()
        #expect(try await place.replica.blobTasks().isEmpty)
        #expect(await place.store.saves == 3)
        #expect(await place.oldStore.saves == 0)
        #expect(await place.store.fetches == 0)
        #expect(await place.events.failures == 0)
    }

    @Test func aMissingPartIsNotLookedUpAgainForItsDate() async throws {
        let place = try await Place()
        try await place.copy("picture", size: 800)
        #expect(try await place.download("picture") == nil)
        #expect(await place.store.fetches == 1)
        #expect(await place.store.dateRequests.isEmpty)
        let data = Self.bytes(800, seed: 1)
        try await place.put(data, of: "picture", parts: [0])
        #expect(try await place.download("picture") == data)

        try await place.copy("video", size: 2600)
        try await place.put(Self.bytes(2600, seed: 2), of: "video", parts: [0])
        await place.store.age(by: CloudOriginals.partsArriveWithin + 60)
        #expect(try await place.download("video") == nil)
        let names = try await place.names(of: "video", parts: 3)
        #expect(await place.store.dateRequests == [[names[0], names[2]]])
    }

    @Test(arguments: [false, true])
    func aNearbyPrefixCannotPreventACompleteCloudDownload(corrupt: Bool) async throws {
        let data = Self.bytes(2600, seed: 4)
        let digest = try Original.data(data).digest()
        let layout = Clip.Blob(size: data.count, part: 1024, digest: digest)
        let place = try await Place()
        let content = Clip.Content(kind: .image, type: "public.png", text: "", length: data.count, blob: layout)
        try await place.replica.edit { try $0.write(Clip(id: "copy", content: content, used: Date()), copied: true) }
        let blob = try await place.blob("copy")
        try await place.put(data, of: "copy", parts: 0..<layout.parts)
        let file = try place.partials.file(for: blob, .near("phone"), digest: digest)
        var prefix = Data(data.prefix(1500))
        if corrupt { prefix[0] ^= 1 }
        try prefix.write(to: file)
        place.partials.keepPrefix(file, of: blob, layout: layout)

        #expect(try await place.download("copy") == data)
        #expect(await place.store.fetches == (corrupt ? 5 : 2))
    }

    /// The other device is still sending: the reader takes each part when it is there, and returns with the whole.
    @Test func aReaderTakesThePartsWhileTheyCome() async throws {
        let data = Self.bytes(2600, seed: 4)
        let place = try await Place()
        try await place.copy("video", size: 2600)
        try await place.put(data, of: "video", parts: [0])
        async let whole = place.download("video")
        try await Task.sleep(for: .milliseconds(100))
        try await place.put(data, of: "video", parts: [1, 2])
        #expect(try await whole == data)
        // Nothing of it in iCloud: nothing to wait for, and no file is left.
        try await place.copy("other", size: 2600)
        #expect(try await place.download("other") == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.partials.folder.path).isEmpty)
    }

    /// Downloads that nobody finishes are not kept: that of a clip that was deleted, that of another way when this
    /// one finished, and one that did not go on for a week.
    @Test func downloadsThatNobodyFinishesAreRemoved() async throws {
        let data = Self.bytes(2600, seed: 9)
        let place = try await Place()
        for id in ["deleted", "old", "video"] { try await place.copy(id, size: 2600) }
        let files = [
            try place.partials.file(for: try await place.blob("deleted"), .cloud),
            try place.partials.file(for: try await place.blob("old"), .cloud),
            try place.partials.file(for: try await place.blob("video"), .near("phone")),
        ]
        for file in files { try Data(count: 1024).write(to: file) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -8 * 86400)], ofItemAtPath: files[1].path)
        try await place.replica.edit { try $0.delete(DocumentKey(.clip, "deleted")) }
        try await place.put(data, of: "video", parts: 0..<3)
        #expect(try await place.download("video") == data)
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.partials.folder.path) == [])
    }

    /// The other device stopped sending long ago. The reader gives up at once, also though it has just written into
    /// its file the parts that were there.
    @Test func aReaderDoesNotWaitForADeviceThatStoppedSending() async throws {
        let data = Self.bytes(2600, seed: 7)
        let place = try await Place()
        try await place.copy("video", size: 2600)
        try await place.put(data, of: "video", parts: [0])
        await place.store.age(by: CloudOriginals.partsArriveWithin + 60)
        let reader = Task { try await place.download("video") }
        let limit = Task {
            try await Task.sleep(for: .seconds(5))
            reader.cancel()
        }
        defer { limit.cancel() }
        #expect(try await reader.value == nil)
    }

    /// A task of the system starts hours after the link looked at the account and the key, or with a link that has
    /// just started. It waits for a look, and then sends.
    @Test func originalsMoveAfterALookAtTheKey() async throws {
        let data = Self.bytes(3000, seed: 10)
        let place = try await Place(holds: ["video": data], isVerified: false)
        try await place.copy("video", size: 3000)
        await place.originals.moveAll()
        #expect(await place.looks.asked == 1)
        #expect(try await place.replica.blobTasks().isEmpty)
        #expect(await place.store.names == Set(try await place.names(of: "video", parts: 3)))
    }

    /// The look finds that the key does not count any more: nothing is sent under it.
    @Test func nothingMovesUnderAKeyThatDoesNotCount() async throws {
        let place = try await Place(holds: ["video": Self.bytes(3000, seed: 11)], isVerified: false, keyCounts: false)
        try await place.copy("video", size: 3000)
        await place.originals.moveAll()
        #expect(await place.looks.asked == 1)
        #expect(await place.store.saves == 0)
        #expect(try await place.replica.blobTasks().count == 1)
    }

    /// In Low Data Mode a large original waits and a small one goes. Its bytes are counted as waiting, not as going.
    /// Changing back to an ordinary path makes the rest eligible.
    @Test func largeOriginalsWaitWhileTheNetworkIsConstrained() async throws {
        let (large, small) = (Self.bytes(5000, seed: 5), Self.bytes(1000, seed: 6))
        let place = try await Place(holds: ["large": large, "small": small], largeData: 2000)
        try await place.copy("large", size: 5000, at: Date(timeIntervalSinceNow: -1))
        try await place.copy("small", size: 1000)
        #expect(try await place.originals.progress() == (count: 2, moving: 6000, waiting: 0))
        await place.originals.setNetwork(.constrained)
        #expect(try await place.originals.progress() == (count: 2, moving: 1000, waiting: 5000))
        await place.originals.moveAll()
        #expect(try await place.replica.blobTasks().map(\.blob.id) == ["large"])
        #expect(try await place.originals.progress() == (count: 1, moving: 0, waiting: 5000))
        #expect(await place.events.wishes == 0)

        await place.originals.setNetwork(.standard)
        await place.originals.moveAll()
        #expect(try await place.replica.blobTasks().isEmpty)
        #expect(try await place.download("large") == large)
    }

    /// What the settings say. Originals that wait for room do not hold up documents, and are not said to; those that
    /// wait for another network are not said to be on their way.
    @Test func theStatusSaysWhatWaits() {
        let now = Date()
        func status(documents: Int = 0, moving: Int = 0, waiting: Int = 0, documentsFull: Bool = false, originalsFull: Bool = false) -> CloudStatus {
            CloudLink.status(
                documents: documents, bytes: (moving, waiting), resealing: nil, documentsHaveNoRoom: documentsFull,
                originalsHaveNoRoom: originalsFull, now: now)
        }
        #expect(status() == .upToDate(now))
        #expect(status(waiting: 1_280_000_000) == .sending(0, bytes: 0, waiting: 1_280_000_000))
        #expect(status(documents: 2, moving: 9000, waiting: 5000) == .sending(2, bytes: 9000, waiting: 5000))
        #expect(status(moving: 9000, originalsFull: true) == .problem(.waitingForRoom))
        #expect(status(documents: 3, documentsFull: true, originalsFull: true) == .problem(.storageFull))
    }

    /// A clip received nearby before its original arrives locally must not be permanently marked sent when
    /// `check()` discovers iCloud lacks its parts. Once the original arrives locally, it uploads cleanly.
    @Test func aMissingSourceDefersWithoutMarkingSentAndUploadsOnceAvailable() async throws {
        let data = Self.bytes(2600, seed: 21)
        let digest = try Original.data(data).digest()
        actor LocalBox {
            var files: [String: Data] = [:]
            func get(_ id: String) -> Original? { files[id].map(Original.data) }
            func put(_ id: String, _ data: Data) { files[id] = data }
        }
        let local = LocalBox()
        let replica = try Replica(path: ":memory:", device: 2)
        let sealer = Sealer(key: VaultKey())
        try await replica.adopt(sealer)
        let store = MemoryBlobStore()
        let partials = Partials(folder: FileManager.default.temporaryDirectory.appending(path: "DeckSyncTests \(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: partials.folder) }
        let originals = CloudOriginals(
            replica: replica, original: { await local.get($0) }, partials: partials,
            stores: { _ in store }, sealer: { sealer }, verified: { true }, oldKeys: { [] }, patience: .milliseconds(10))
        await originals.setNetwork(.standard)

        // Device 1 (nearby-only, no iCloud) created the clip and sent only the document so far.
        let sender = try Replica(path: ":memory:", device: 1)
        let content = Clip.Content(
            kind: .file, type: "public.mpeg-4", text: "", length: data.count,
            blob: .init(size: data.count, part: 1024, digest: digest))
        try await sender.edit { try $0.write(Clip(id: "video", content: content, used: Date()), copied: true) }
        let doc = try #require(try await sender.document(DocumentKey(.clip, "video")))
        try await replica.receive([(DocumentKey(.clip, "video"), doc)])

        // Missing-blob check runs before the nearby download finishes.
        let missing = try await CloudBlobs(store: store, sealer: sealer).missing(replica.blobs().map { ($0.blob, $0.layout.parts) })
        try await replica.sendAgain(missing)
        await originals.moveAll()

        // Active queue is empty (status settles), nothing uploaded yet, and row is deferred as missing (not sent).
        #expect(try await replica.blobTasks().isEmpty)
        #expect(await store.saves == 0)
        #expect(try await replica.missingBlobIDs() == ["video"])

        // Later the nearby download finishes and saves the original locally.
        await local.put("video", data)
        await originals.originalAvailable("video")
        await originals.moveAll()

        #expect(try await replica.blobTasks().isEmpty)
        #expect(try await replica.missingBlobIDs().isEmpty)
        #expect(await store.saves == 3)
        let file = try #require(try await originals.blob("video", progress: { _ in }))
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try Data(contentsOf: file) == data)
    }

    /// A local file replaced with different same-length bytes does not upload corrupted parts under the old digest,
    /// and resumes once the matching bytes are present again via `retryMissing()`.
    @Test func aMutatedLocalFileIsRefusedUntilMatchingBytesReturn() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "DeckSyncTests \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "photo.png")
        let expected = Self.bytes(2600, seed: 31)
        let wrong = Self.bytes(2600, seed: 32)
        let digest = try Original.data(expected).digest()
        try wrong.write(to: file)

        let replica = try Replica(path: ":memory:", device: 1)
        let sealer = Sealer(key: VaultKey())
        try await replica.adopt(sealer)
        let store = MemoryBlobStore()
        let partials = Partials(folder: folder.appending(path: "Partials"))
        let originals = CloudOriginals(
            replica: replica, original: { _ in .file(file) }, partials: partials,
            stores: { _ in store }, sealer: { sealer }, verified: { true }, oldKeys: { [] }, patience: .milliseconds(10))
        await originals.setNetwork(.standard)

        let content = Clip.Content(
            kind: .image, type: "public.png", text: "", length: expected.count,
            blob: .init(size: expected.count, part: 1024, digest: digest))
        try await replica.edit { try $0.write(Clip(id: "photo", content: content, used: Date()), copied: true) }

        await originals.moveAll()
        #expect(await store.saves == 0)
        #expect(try await replica.missingBlobIDs() == ["photo"])

        // Restoring the real bytes and retrying picks the upload back up cleanly.
        try expected.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(2)], ofItemAtPath: file.path)
        await originals.retryMissing()
        await originals.moveAll()
        #expect(await store.saves == 3)
        #expect(try await replica.missingBlobIDs().isEmpty)
    }

    /// If `originalAvailable` fires while `step()` is mid-flight checking CloudKit for missing parts, the upload
    /// must not be stranded in the deferred `missing` state.
    @Test func originalAvailableDuringInFlightMissingCheckRetriesWithoutGettingStuck() async throws {
        let data = Self.bytes(2600, seed: 41)
        let digest = try Original.data(data).digest()
        actor LocalBox {
            var files: [String: Data] = [:]
            func get(_ id: String) -> Original? { files[id].map(Original.data) }
            func put(_ id: String, _ data: Data) { files[id] = data }
        }
        let local = LocalBox()
        let replica = try Replica(path: ":memory:", device: 2)
        let sealer = Sealer(key: VaultKey())
        try await replica.adopt(sealer)
        let store = MemoryBlobStore()
        let partials = Partials(folder: FileManager.default.temporaryDirectory.appending(path: "DeckSyncTests \(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: partials.folder) }
        let originals = CloudOriginals(
            replica: replica, original: { await local.get($0) }, partials: partials,
            stores: { _ in store }, sealer: { sealer }, verified: { true }, oldKeys: { [] }, patience: .milliseconds(10))
        await originals.setNetwork(.standard)

        let sender = try Replica(path: ":memory:", device: 1)
        let content = Clip.Content(
            kind: .file, type: "public.mpeg-4", text: "", length: data.count,
            blob: .init(size: data.count, part: 1024, digest: digest))
        try await sender.edit { try $0.write(Clip(id: "video", content: content, used: Date()), copied: true) }
        let doc = try #require(try await sender.document(DocumentKey(.clip, "video")))
        try await replica.receive([(DocumentKey(.clip, "video"), doc)])
        let blob = try #require(try await replica.blob(of: "video"))
        try await replica.sendAgain([(blob, 0)])

        // While `step()` is suspended in `blobs.present` (before `deferMissing`), the original arrives locally.
        await store.onNextSuites {
            await local.put("video", data)
            await originals.originalAvailable("video")
        }

        await originals.moveAll()
        #expect(try await replica.blobTasks().isEmpty)
        #expect(try await replica.missingBlobIDs().isEmpty)
        #expect(await store.saves == 3)
        let file = try #require(try await originals.blob("video", progress: { _ in }))
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try Data(contentsOf: file) == data)
    }
}
