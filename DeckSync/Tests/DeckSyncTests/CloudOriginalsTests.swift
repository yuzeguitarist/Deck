// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import Foundation
import Testing

@testable import DeckSync

/// What `CloudLink` does with originals, on the real replica, with the zones of parts in memory.
@Suite(.timeLimit(.minutes(1)))
struct CloudOriginalsTests {
    /// What the link was told.
    private actor Events {
        private(set) var all: [CloudOriginals.Event] = []
        func add(_ event: CloudOriginals.Event) { all.append(event) }

        var failures: Int { all.filter { if case .failed = $0 { true } else { false } }.count }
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
        }

        deinit { try? FileManager.default.removeItem(at: partials.folder) }

        /// A copy of a clip on this device, in parts of 1 KB.
        func copy(_ id: String, size: Int, at date: Date = Date()) async throws {
            let content = Clip.Content(kind: .image, type: "public.png", text: "", length: size, blob: .init(size: size, part: 1024))
            try await replica.edit(at: date) { try $0.write(Clip(id: id, content: content, used: date), copied: true) }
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

    /// Two parts go at once. Only those that iCloud took without a gap from the first one count, and the next step
    /// goes on after them.
    @Test func twoPartsGoAtOnceAndOnlyAnUnbrokenRowCounts() async throws {
        let data = Self.bytes(5000, seed: 1)
        let place = try await Place(holds: ["video": data])
        try await place.copy("video", size: 5000)
        let names = try await place.names(of: "video", parts: 5)

        await place.store.failSaves([names[0]])
        await place.originals.moveAll()
        #expect(await place.store.names == [names[1]])
        #expect(try await place.replica.blobTasks().map(\.done) == [0])

        await place.store.failSaves([names[1]])
        await place.originals.retry()
        await place.originals.moveAll()
        #expect(try await place.replica.blobTasks().map(\.done) == [1])
        #expect(await place.events.failures == 2)

        await place.store.failSaves([])
        await place.originals.retry()
        let before = await place.store.saves
        await place.originals.moveAll()
        #expect(await place.store.saves - before == 4)
        #expect(try await place.replica.blobTasks().isEmpty)
        #expect(await place.store.names == Set(names))
        #expect(try await place.download("video") == data)
    }

    /// A device that does not have the original takes its parts from the zone of an older key, one at a time, and
    /// seals them with the key that counts.
    @Test func partsOfAnOlderKeyAreSealedAgain() async throws {
        let data = Self.bytes(2600, seed: 2)
        let place = try await Place()
        try await place.copy("picture", size: 2600)
        try await place.put(data, of: "picture", parts: 0..<3, isOld: true)
        await place.originals.moveAll()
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
        #expect(await place.events.failures == 0)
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
    /// When it ends, the link is asked to send again.
    @Test func largeOriginalsWaitWhileTheNetworkIsConstrained() async throws {
        let (large, small) = (Self.bytes(5000, seed: 5), Self.bytes(1000, seed: 6))
        let place = try await Place(holds: ["large": large, "small": small], largeData: 2000)
        try await place.copy("large", size: 5000, at: Date(timeIntervalSinceNow: -1))
        try await place.copy("small", size: 1000)
        #expect(await place.originals.bytesLeft() == (moving: 6000, waiting: 0))
        await place.originals.setLargeDataAllowed(false)
        #expect(await place.events.steps == 1)
        #expect(await place.originals.bytesLeft() == (moving: 1000, waiting: 5000))
        await place.originals.moveAll()
        #expect(try await place.replica.blobTasks().map(\.blob.id) == ["large"])
        #expect(await place.originals.bytesLeft() == (moving: 0, waiting: 5000))
        #expect(await place.events.wishes == 0)

        await place.originals.setLargeDataAllowed(true)
        #expect(await place.events.wishes == 1)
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
}
