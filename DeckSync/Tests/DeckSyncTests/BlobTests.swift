// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import Foundation
import Testing

@testable import DeckSync

/// Takes the steps of Spec/Blobs.tla in random order on the real code.
struct BlobTests {
    private static let id = "picture"
    private static let key = DocumentKey(.clip, id)
    /// Three parts: two full ones and a shorter one.
    private static let layout = Clip.Blob(size: 2600, part: 1024)

    private static func picture(at step: Int) -> Clip {
        let content = Clip.Content(kind: .image, type: "public.png", text: "", length: layout.size, blob: layout)
        return Clip(id: id, content: content, used: date(step))
    }

    private static func date(_ step: Int) -> Date { Date(timeIntervalSinceNow: Double(step) - 10_000) }

    /// Every copy has data of its own, so a file that mixes two of them shows.
    private static func data(of blob: Replica.Blob) -> Data {
        var dice = Dice(Int(truncatingIfNeeded: blob.stamp.time ^ blob.stamp.device))
        return Data((0..<layout.size).map { _ in UInt8(truncatingIfNeeded: dice.next()) })
    }

    private final class World {
        let sealer = Sealer(key: VaultKey())
        let store = MemoryBlobStore()
        let blobs: CloudBlobs
        var replicas: [Replica] = []
        var partials: [Partials] = []
        /// The part that a device has on its way, and whether iCloud has it already.
        var sending: [Int: (task: Replica.BlobTask, part: Int, isPut: Bool)] = [:]
        /// What is in iCloud: the document.
        var server = Document()
        /// Devices that have not noticed yet that iCloud lost all data.
        var stale: Set<Int> = []
        var wholeFiles = 0

        init(devices: Int) async throws {
            blobs = CloudBlobs(store: store, sealer: sealer)
            for number in 0..<devices {
                let replica = try Replica(path: ":memory:", device: UInt64(number + 1))
                try await replica.adopt(sealer)
                replicas.append(replica)
                partials.append(Partials(folder: FileManager.default.temporaryDirectory.appending(path: "DeckSyncTests \(UUID().uuidString)")))
            }
        }

        deinit {
            for partials in partials { try? FileManager.default.removeItem(at: partials.folder) }
        }

        func meet(_ device: Int) async throws {
            let replica = replicas[device]
            let name = sealer.name(of: BlobTests.key)
            if !server.isEmpty { try await replica.merge([.init(name: name, key: BlobTests.key, document: server, base: Data([1]))]) }
            guard let sent = try await replica.outgoing(name) else { return }
            server = sent.document
            try await replica.confirm(sent, base: Data([1]))
        }

        func task(_ device: Int, _ action: Replica.BlobTask.Action) async throws -> Replica.BlobTask? {
            try await replicas[device].blobTasks().first { $0.action == action && ($0.action == .delete || $0.done < $0.parts) }
        }

        func begin(_ device: Int) async throws {
            guard sending[device] == nil, let task = try await task(device, .upload) else { return }
            sending[device] = (task, task.done, false)
        }

        func put(_ device: Int) async throws {
            guard let (task, part, isPut) = sending[device], !isPut else { return }
            let data = BlobTests.data(of: task.blob).subdata(in: BlobTests.layout.range(of: part))
            try await blobs.upload(data, part: part, of: task.blob, parts: task.parts)
            sending[device] = (task, part, true)
        }

        func record(_ device: Int) async throws {
            guard let (task, part, isPut) = sending.removeValue(forKey: device) else { return }
            if isPut { _ = try await replicas[device].saved(task, through: part + 1) }
        }

        func fail(_ device: Int, isPut: Bool) async throws {
            if isPut { try await put(device) }
            sending[device] = nil
        }

        func end(_ device: Int) async throws {
            guard sending[device] == nil, let task = try await replicas[device].blobTasks().first(where: { $0.action == .upload && $0.done == $0.parts })
            else { return }
            try await replicas[device].finish(task)
        }

        func clean(_ device: Int) async throws {
            guard sending[device] == nil, let task = try await task(device, .delete) else { return }
            try await blobs.delete(task.blob, parts: task.parts)
            try await replicas[device].finish(task)
        }

        func lose() async {
            await store.lose()
            stale = Set(replicas.indices)
        }

        func notice(_ device: Int) async throws {
            guard stale.remove(device) != nil else { return }
            try await replicas[device].forgetCloud()
        }

        /// A complete file has the data of one copy and of no other.
        func read(_ device: Int) async throws {
            guard let blob = try await replicas[device].blob(of: BlobTests.id), let layout = try await replicas[device].layout(of: blob) else { return }
            let file = try partials[device].file(for: blob, .cloud)
            guard try await blobs.download(blob, layout, into: file) else { return }
            #expect(try Data(contentsOf: file) == BlobTests.data(of: blob))
            try FileManager.default.removeItem(at: file)
            wholeFiles += 1
        }

        /// Every part, one after another, as long as nothing else happens.
        func send(_ device: Int) async throws {
            while try await task(device, .upload) != nil {
                try await begin(device)
                try await put(device)
                try await record(device)
            }
            try await end(device)
        }

        func settle() async throws {
            for device in replicas.indices { try await notice(device) }
            for _ in 0..<6 {
                for device in replicas.indices {
                    try await put(device)
                    try await record(device)
                    try await meet(device)
                    try await send(device)
                    try await end(device)
                    while try await task(device, .delete) != nil { try await clean(device) }
                }
            }
        }
    }

    @Test func theDataOfTheClipIsThereAndNothingElse() async throws {
        var wholeFiles = 0
        for seed in 0..<300 {
            var dice = Dice(seed)
            let world = try await World(devices: 2 + dice.roll(2))
            for step in 1...70 {
                let device = dice.roll(world.replicas.count)
                let replica = world.replicas[device]
                switch dice.roll(18) {
                case 0: try await replica.edit(at: Self.date(step)) { try $0.write(Self.picture(at: step), copied: true) }
                case 1 where dice.chance(60): try await replica.edit(at: Self.date(step)) { try $0.delete(Self.key) }
                case 2...3: try await world.meet(device)
                case 4...5: try await world.begin(device)
                case 6...7: try await world.put(device)
                case 8...9: try await world.record(device)
                case 10: try await world.fail(device, isPut: dice.chance(50))
                case 11: try await world.end(device)
                case 12:
                    let other = world.replicas[dice.roll(world.replicas.count)]
                    if other !== replica, let document = try await other.document(Self.key) { try await replica.receive([(Self.key, document)]) }
                case 13 where dice.chance(40): await world.lose()
                case 14: try await world.notice(device)
                case 15: try await world.read(device)
                case 16: try await world.send(device)
                default: try await world.clean(device)
                }
            }
            try await world.settle()
            var wanted: Set<String> = []
            for replica in world.replicas {
                #expect(try await replica.blobTasks().isEmpty, "seed \(seed)")
                if let blob = try await replica.blob(of: Self.id) { wanted.formUnion((0..<Self.layout.parts).map { world.sealer.name(of: blob, part: $0) }) }
            }
            #expect(await world.store.names == wanted, "seed \(seed)")
            for device in world.replicas.indices { try await world.read(device) }
            wholeFiles += world.wholeFiles
        }
        #expect(wholeFiles > 150)
    }

    private struct Plain: Hashable {
        let blob: Replica.Blob
        let action: Replica.BlobTask.Action
    }

    private static func plain(_ replica: Replica) async throws -> Set<Plain> {
        Set(try await replica.blobTasks().map { Plain(blob: $0.blob, action: $0.action) })
    }

    /// A record of the data must never be taken for the record of the clip.
    @Test func dataAndClipsHaveDifferentNames() async throws {
        let sealer = Sealer(key: VaultKey())
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(sealer)
        try await replica.edit { try $0.write(Self.picture(at: 1), copied: true) }
        let first = try #require(try await replica.blob(of: Self.id))
        #expect(sealer.name(of: first, part: 0) != sealer.name(of: Self.key))
        try await replica.edit { try $0.write(Self.picture(at: 2), copied: true) }
        let second = try #require(try await replica.blob(of: Self.id))
        #expect(sealer.name(of: first, part: 0) != sealer.name(of: second, part: 0))
        #expect(try await Self.plain(replica) == [.init(blob: first, action: .delete), .init(blob: second, action: .upload)])
        #expect(try await replica.blobTasks().allSatisfy { $0.parts == 3 && $0.size == 2600 && $0.done == 0 })
    }

    /// After a purge, a new key or another account iCloud has no data at all.
    @Test func originalsAreSentAgainToAnEmptyCloud() async throws {
        let first = Sealer(key: VaultKey())
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(first)
        try await replica.edit { try $0.write(Self.picture(at: 1), copied: true) }
        for change in [{ try await replica.forgetCloud() }, { try await replica.adopt(Sealer(key: VaultKey())) }] {
            let upload = try #require(try await replica.blobTasks().first)
            let counted = try #require(try await replica.saved(upload, through: 3))
            try await replica.finish(counted)
            #expect(try await replica.blobTasks().isEmpty)
            try await change()
            let again = try #require(try await replica.blobTasks().first)
            #expect(again.blob == upload.blob && again.action == .upload && again.done == 0)
            try await replica.finish(counted)
            #expect(try await replica.blobTasks() == [again])
            // Parts that were counted before the cloud lost everything go again. A part that was on its way then does
            // not count for the upload that began anew, also when it is the first one.
            _ = try #require(try await replica.saved(again, through: 2))
            try await replica.forgetCloud()
            #expect(try await replica.blobTasks().map(\.done) == [0])
            #expect(try await replica.saved(again, through: 1) == nil)
        }
    }

    /// Any device can send data again to an empty cloud, also what another one made. The clip may go
    /// while that is under way.
    @Test func dataThatArrivedTooLateGoesAgain() async throws {
        let sealer = Sealer(key: VaultKey())
        let (other, replica) = (try Replica(path: ":memory:", device: 1), try Replica(path: ":memory:", device: 2))
        try await replica.adopt(sealer)
        try await other.edit { try $0.write(Self.picture(at: 1), copied: true) }
        try await replica.receive([(Self.key, try #require(try await other.document(Self.key)))])
        try await replica.forgetCloud()
        let upload = try #require(try await replica.blobTasks().first)
        try await other.edit { try $0.delete(Self.key) }
        try await replica.receive([(Self.key, try #require(try await other.document(Self.key)))])
        try await replica.finish(upload)
        #expect(try await Self.plain(replica) == [.init(blob: upload.blob, action: .delete)])
    }

    /// The device that sent the data of another device, and finished before the clip changed, deletes it too:
    /// the other device may have deleted it before it was sent.
    @Test func whoSentTheDataOfAnotherDeviceClearsItAway() async throws {
        let sealer = Sealer(key: VaultKey())
        let (other, replica) = (try Replica(path: ":memory:", device: 1), try Replica(path: ":memory:", device: 2))
        try await replica.adopt(sealer)
        try await other.edit { try $0.write(Self.picture(at: 1), copied: true) }
        try await replica.receive([(Self.key, try #require(try await other.document(Self.key)))])
        try await replica.forgetCloud()
        let upload = try #require(try await replica.blobTasks().first)
        try await replica.finish(try #require(try await replica.saved(upload, through: 3)))
        #expect(try await replica.blobTasks().isEmpty)
        try await other.edit { try $0.delete(Self.key) }
        try await replica.receive([(Self.key, try #require(try await other.document(Self.key)))])
        #expect(try await Self.plain(replica) == [.init(blob: upload.blob, action: .delete)])
    }

    /// The device that made the older copy may never come back.
    @Test func theDataOfAReplacedVersionIsClearedAway() async throws {
        let sealer = Sealer(key: VaultKey())
        let (lost, replica) = (try Replica(path: ":memory:", device: 1), try Replica(path: ":memory:", device: 2))
        try await replica.adopt(sealer)
        try await lost.edit(at: Self.date(1)) { try $0.write(Self.picture(at: 1), copied: true) }
        try await replica.edit(at: Self.date(2)) { try $0.write(Self.picture(at: 2), copied: true) }
        let (old, new) = (try #require(try await lost.blob(of: Self.id)), try #require(try await replica.blob(of: Self.id)))
        let document = try #require(try await lost.document(Self.key))
        try await replica.merge([.init(name: sealer.name(of: Self.key), key: Self.key, document: document, base: Data([1]))])
        #expect(try await Self.plain(replica) == [.init(blob: old, action: .delete), .init(blob: new, action: .upload)])
    }

    /// Sync was turned off before everything was sent. The new replica finds out what is missing, and an upload
    /// goes on from the first part that iCloud does not have.
    @Test func missingDataIsSentAgainUnlessTheClipHasChanged() async throws {
        let sealer = Sealer(key: VaultKey())
        let (old, replica) = (try Replica(path: ":memory:", device: 1), try Replica(path: ":memory:", device: 1))
        try await old.edit(at: Self.date(1)) { try $0.write(Self.picture(at: 1), copied: true) }
        try await replica.adopt(sealer)
        let document = try #require(try await old.document(Self.key))
        try await replica.merge([.init(name: sealer.name(of: Self.key), key: Self.key, document: document, base: Data([1]))])
        #expect(try await replica.blobTasks().isEmpty)
        let blob = try #require(try await replica.blobs().first?.blob)
        try await replica.sendAgain([(blob, 2)])
        #expect(try await replica.blobTasks().map(\.done) == [2])
        // An upload under way goes on from the earlier of the two places.
        try await replica.sendAgain([(blob, 1)])
        try await replica.sendAgain([(blob, 2)])
        #expect(try await replica.blobTasks().map(\.done) == [1])
        try await replica.edit { try $0.delete(Self.key) }
        try await replica.sendAgain([(blob, 0)])
        #expect(try await Self.plain(replica) == [.init(blob: blob, action: .delete)])
    }

    /// A replica of a development build has the table of large data without the columns of parts.
    @Test func anOlderTableGetsTheColumnsOfParts() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "DeckSyncTests \(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            let database = try Database(path: file.path)
            try database.execute(
                """
                CREATE TABLE sync_blobs(
                    id TEXT NOT NULL, time INTEGER NOT NULL, device INTEGER NOT NULL, action INTEGER NOT NULL,
                    PRIMARY KEY(id, time, device)
                ) WITHOUT ROWID;
                INSERT INTO sync_blobs VALUES('a', 1, 2, 1);
                """)
        }
        let replica = try Replica(path: file.path, device: 1)
        let task = try #require(try await replica.blobTasks().first)
        #expect(task.blob.id == "a" && task.parts == 0 && task.done == 0)
        try await replica.edit { try $0.write(Self.picture(at: 1), copied: true) }
        #expect(try await replica.blobBytesLeft() == 2600)
    }

    @Test func bytesLeftCountWhatIsNotSent() async throws {
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.edit { try $0.write(Self.picture(at: 1), copied: true) }
        let upload = try #require(try await replica.blobTasks().first)
        #expect(try await replica.blobBytesLeft() == 2600)
        let counted = try #require(try await replica.saved(upload, through: 2))
        #expect(try await replica.blobBytesLeft() == 2600 - 2600 * 2 / 3)
        // Nothing else is counted meanwhile.
        #expect(try await replica.saved(upload, through: 1) == nil)
        try await replica.finish(try #require(try await replica.saved(counted, through: 3)))
        #expect(try await replica.blobBytesLeft() == 0)
    }

    /// Upload tasks name all originals that iCloud lacks only once the documents are sent and the originals were looked
    /// for. A new key makes both untrue again.
    @Test func unsentOriginalsAreKnownAfterTheDocumentsAndTheCheck() async throws {
        let sealer = Sealer(key: VaultKey())
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(sealer)
        try await replica.edit { try $0.write(Self.picture(at: 1), copied: true) }
        try await replica.setState("cloud.checked-blobs", Data([1]))
        #expect(try await !replica.knowsUnsentBlobs())
        let sent = try #require(try await replica.outgoing(sealer.name(of: Self.key)))
        try await replica.confirm(sent, base: Data([1]))
        // The upload still waits, and it is among the tasks.
        #expect(try await replica.knowsUnsentBlobs())
        #expect(try await replica.blobTasks().map(\.blob.id) == [Self.id])
        try await replica.adopt(Sealer(key: VaultKey()))
        #expect(try await !replica.knowsUnsentBlobs())
    }

    /// A record that could not be looked up is not taken to be in iCloud. The search ends without an answer,
    /// so it is not marked as done and starts again later.
    @Test func aLookupThatFailedIsNoAnswer() throws {
        let names = (1...5).map { "part \($0)" }
        let zone = CKRecordZone.ID(zoneName: "Blobs")
        func found(_ index: Int, suite: Int?) -> Result<CKRecord, any Error> {
            let record = CKRecord(recordType: "Blob", recordID: CKRecord.ID(recordName: names[index], zoneID: zone))
            record["suite"] = suite
            return .success(record)
        }
        var results: [String: Result<CKRecord, any Error>] = [
            names[0]: found(0, suite: 0x0201), names[1]: found(1, suite: 0x0202), names[2]: .failure(CKError(.unknownItem)),
            names[3]: .failure(CKError(.zoneNotFound)), names[4]: found(4, suite: nil),
        ]
        let suites = try CloudBlobStore.suites(of: names, by: results)
        #expect(suites[names[0]] == .some(SuiteID(rawValue: 0x0201)) && suites[names[1]] == .some(SuiteID(rawValue: 0x0202)))
        #expect(suites[names[2]] == nil && suites[names[3]] == nil)
        #expect(suites[names[4]] == .some(nil))
        results[names[4]] = .failure(CKError(.serviceUnavailable))
        #expect(throws: CKError.self) { try CloudBlobStore.suites(of: names, by: results) }
        results[names[4]] = nil
        #expect(throws: CKError.self) { try CloudBlobStore.suites(of: names, by: results) }
    }

    /// Of every copy the first part that iCloud lacks or has sealed with another suite. A lookup that failed is no
    /// answer.
    @Test(arguments: [false, true])
    func oneInvalidLayoutDoesNotStopDelivery(cloud: Bool) async throws {
        let replica = try Replica(path: ":memory:", device: 1)
        let layouts: [Clip.Blob] = [.init(size: CloudBlobs.sizeLimit + 1), .init(size: 201 * 1024, part: 1024), Self.layout]
        let records = layouts.enumerated().map { index, layout in
            var document = Document()
            let content = Clip.Content(kind: .image, type: "public.png", text: "", blob: layout)
            document.set(Clip.Field.content, to: content.encoded(), at: Stamp(time: 1, device: 2))
            return (DocumentKey(.clip, String(index)), document)
        }
        if cloud {
            try await replica.merge(records.map { .init(name: $0.0.id, key: $0.0, document: $0.1, base: Data([1])) })
        } else {
            try await replica.receive(records)
        }
        #expect(try await replica.documents(.clip).map { $0.0.id } == ["2"])
        #expect(try await replica.blob(of: "2") != nil)
    }

    @Test func aLateDeleteCannotFinishANewerRound() async throws {
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.edit { try $0.write(Self.picture(at: 1), copied: true) }
        try await replica.edit { try $0.delete(Self.key) }
        let old = try #require(try await replica.blobTasks().first)
        try await replica.forgetCloud()
        let current = try #require(try await replica.blobTasks().first)
        try await replica.finish(old)
        #expect(try await replica.blobTasks() == [current])
    }

    @Test func staleOutOfBudgetTasksAreSkipped() async throws {
        let store = MemoryBlobStore()
        let cloud = CloudBlobs(store: store, sealer: Sealer(key: VaultKey()))
        let bad = Replica.Blob(id: "old", stamp: .zero)
        let good = Replica.Blob(id: "valid", stamp: .zero)
        try await cloud.delete(bad, parts: 201)
        let result = try await cloud.missing([(bad, 201), (good, 1)])
        #expect(result.map(\.blob) == [good])
        #expect(await store.deletionRequests.isEmpty)
        #expect(await store.suiteRequests == [1])
    }

    @Test func theCheckFindsTheFirstMissingPart() async throws {
        let store = MemoryBlobStore()
        let sealer = Sealer(key: VaultKey())
        let blobs = CloudBlobs(store: store, sealer: sealer)
        var profile = CryptoProfile.make(usesEnclave: false)
        profile.storage = SuitePolicy(offered: [.storageChaCha], accepted: [.storageAES])
        let older = CloudBlobs(store: store, sealer: Sealer(key: sealer.key, profile: profile))
        let (a, b, c) = (Replica.Blob(id: "a", stamp: Stamp(time: 1, device: 1)), Replica.Blob(id: "b", stamp: Stamp(time: 2, device: 1)),
            Replica.Blob(id: "c", stamp: Stamp(time: 3, device: 1)))
        for index in 0..<3 { try await blobs.upload(Data([1]), part: index, of: a, parts: 3) }
        try await blobs.upload(Data([1]), part: 0, of: b, parts: 3)
        try await blobs.upload(Data([1]), part: 2, of: b, parts: 3)
        try await blobs.upload(Data([1]), part: 0, of: c, parts: 2)
        try await older.upload(Data([1]), part: 1, of: c, parts: 2)
        let missing = try await blobs.missing([(a, 3), (b, 3), (c, 2)])
        #expect(missing.map(\.blob) == [b, c] && missing.map(\.from) == [1, 1])
        await store.fail([sealer.name(of: a, part: 1)])
        await #expect(throws: CKError.self) { try await blobs.missing([(a, 3)]) }
    }

    @Test func whatWasRefusedWaitsLongerEachTime() {
        var refusals = Refusals()
        var now = ContinuousClock.now
        var pauses: [Duration] = []
        for _ in 0..<14 {
            refusals.refuse("a", at: now)
            #expect(refusals.holdsBack("a", at: now) && !refusals.holdsBack("b", at: now) && !refusals.holdsAll(at: now))
            let next = try! #require(refusals.next(after: now))
            pauses.append(next - now)
            now = next
            #expect(!refusals.holdsBack("a", at: now))
        }
        #expect(pauses.first == .seconds(2) && pauses.last == .seconds(3600) && pauses == pauses.sorted())

        refusals.refuseAll(forRoom: true, at: now)
        refusals.refuseAll(forRoom: true, at: now)
        #expect(refusals.hasNoRoom && refusals.holdsAll(at: now) && !refusals.holdsAll(at: now + .seconds(2)))
        refusals.accept("b")
        #expect(!refusals.hasNoRoom && !refusals.holdsAll(at: now))
    }

    /// One original that did not fit into iCloud used to stop all sync. Now it holds back only originals that are at
    /// least as large, for an hour or until iCloud takes another one. Documents have refusals of their own.
    @Test func anOriginalWithoutRoomHoldsBackNeitherDocumentsNorSmallerOnes() {
        let now = ContinuousClock.now
        let gigabyte = 1_000_000_000
        func task(_ id: String, _ size: Int) -> Replica.BlobTask {
            Replica.BlobTask(blob: .init(id: id, stamp: Stamp(time: 1, device: 1)), action: .upload, parts: size / Clip.Blob.partSize + 1, size: size)
        }
        var originals = Refusals()
        CloudOriginals.refuse(CKError(.quotaExceeded), of: task("video", gigabyte), in: &originals, at: now)
        #expect(!originals.holdsAll(at: now) && !originals.holdsBack("picture", at: now))
        #expect(!originals.holdsBack(size: 1_000_000, at: now) && originals.holdsBack(size: gigabyte, at: now) && originals.holdsBack(size: 2 * gigabyte, at: now))
        #expect(originals.hasNoRoom)
        #expect(originals.next(after: now) == now + .seconds(3600) && !originals.holdsBack(size: gigabyte, at: now + .seconds(3600)))
        // A smaller one that did not fit either lowers the bar.
        CloudOriginals.refuse(CKError(.quotaExceeded), of: task("film", 300_000_000), in: &originals, at: now)
        #expect(originals.holdsBack(size: 300_000_000, at: now) && !originals.holdsBack(size: 1_000_000, at: now))
        originals.accept("picture")
        #expect(!originals.hasNoRoom && !originals.holdsBack(size: gigabyte, at: now))
        // Without a network everything waits, and the next answer is the same for all.
        CloudOriginals.refuse(CKError(.networkUnavailable), of: task("picture", 1_000_000), in: &originals, at: now)
        #expect(originals.holdsAll(at: now))
    }

    /// An extension reads nothing that is larger than it can hold, and leaves parts to the app.
    @Test func theCourierTakesOnlySmallOriginalsOfOnePart() {
        func task(size: Int, done: Int = 0, _ action: Replica.BlobTask.Action = .upload) -> Replica.BlobTask {
            let layout = Clip.Blob(size: size)
            return Replica.BlobTask(blob: .init(id: "a", stamp: .zero), action: action, parts: layout.parts, done: done, size: size)
        }
        #expect(CloudCourier.takes(task(size: CloudCourier.sizeLimit)))
        #expect(!CloudCourier.takes(task(size: CloudCourier.sizeLimit + 1)))
        #expect(!CloudCourier.takes(task(size: 1000, done: 1)))
        #expect(!CloudCourier.takes(task(size: 1000, .delete)))
        #expect(!CloudCourier.takes(task(size: Clip.Blob.partSize + 1)))
    }

    @Test func originalReaderDetectsSameLengthInPlaceModification() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "DeckSyncTests \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "live.bin")
        let v1 = Data(repeating: 0x11, count: 4096)
        let v2 = Data(repeating: 0x22, count: 4096)
        try v1.write(to: file)

        let reader = try OriginalReader(.file(file))
        #expect(try reader.read(0..<2048) == Data(repeating: 0x11, count: 2048))

        // Overwrite in place with the exact same byte count and bump modification time.
        let writer = try FileHandle(forWritingTo: file)
        try writer.seek(toOffset: 0)
        try writer.write(contentsOf: v2)
        try writer.synchronize()
        try writer.close()
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(2)], ofItemAtPath: file.path)

        #expect(throws: CocoaError.self) { _ = try reader.read(2048..<4096) }
    }

    @Test func cloudBlobsRejectsCorruptResumedPartialAndHealsCorruptFullFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "DeckSyncTests \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = MemoryBlobStore()
        let sealer = Sealer(key: VaultKey())
        let blobs = CloudBlobs(store: store, sealer: sealer)
        let data = Data((0..<2600).map { UInt8(($0 * 37) & 0xFF) })
        let digest = try Original.data(data).digest()
        let layout = Clip.Blob(size: data.count, part: 1024, digest: digest)
        let blob = Replica.Blob(id: "img", stamp: Stamp(time: 10, device: 1))
        for index in 0..<layout.parts {
            try await blobs.upload(data.subdata(in: layout.range(of: index)), part: index, of: blob, parts: layout.parts)
        }

        // 1) Corrupted first part already on disk: resume appends valid remaining parts, fails whole digest, deletes corrupt file.
        let partial = folder.appending(path: "partial")
        try Data(repeating: 0xFF, count: 1024).write(to: partial)
        await #expect(throws: SealError.rejected) {
            _ = try await blobs.download(blob, layout, into: partial)
        }
        #expect(!FileManager.default.fileExists(atPath: partial.path))
        // Next download starts clean from part 0 and succeeds.
        #expect(try await blobs.download(blob, layout, into: partial))
        #expect(try Data(contentsOf: partial) == data)

        // 2) Pre-existing file of exact full length with wrong bytes is detected and re-fetched cleanly.
        try Data(repeating: 0xEE, count: data.count).write(to: partial)
        #expect(try await blobs.download(blob, layout, into: partial))
        #expect(try Data(contentsOf: partial) == data)
    }

    @Test func unsentBlobsIncludesUploadAndDeferredMissingRowsOnly() async throws {
        let replica = try Replica(path: ":memory:", device: 1)
        @Sendable func makeClip(_ id: String, at step: Int) -> Clip {
            let content = Clip.Content(kind: .image, type: "public.png", text: "", length: 1024, blob: .init(size: 1024, part: 1024))
            return Clip(id: id, content: content, used: Self.date(step))
        }
        try await replica.edit { editor in
            try editor.write(makeClip("queued", at: 1), copied: true)
            try editor.write(makeClip("deferred", at: 2), copied: true)
            try editor.write(makeClip("sent", at: 3), copied: true)
            try editor.write(makeClip("deleted", at: 4), copied: true)
        }
        let tasks = Dictionary(uniqueKeysWithValues: try await replica.blobTasks().map { ($0.blob.id, $0) })
        try await replica.deferMissing(try #require(tasks["deferred"]))
        let sentTask = try #require(tasks["sent"])
        let sentCounted = try #require(try await replica.saved(sentTask, through: 1))
        try await replica.finish(sentCounted)
        try await replica.edit { try $0.delete(DocumentKey(.clip, "deleted")) }

        let unsent = Set(try await replica.unsentBlobs().map(\.id))
        #expect(unsent == ["queued", "deferred"])
    }

    @Test func measureAndDigestUsesSingleDescriptorAndRespectsMaxSize() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "DeckSyncTests \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let file = folder.appending(path: "sample.bin")
        let bytes = Data((0..<4096).map { UInt8($0 & 0xFF) })
        try bytes.write(to: file)

        let measured = try #require(try Original.file(file).measureAndDigest(maxSize: 4096))
        #expect(measured.size == 4096)
        #expect(measured.digest == (try Original.data(bytes).digest()))
        #expect(try Original.file(file).measureAndDigest(maxSize: 4095) == nil)

        let empty = folder.appending(path: "empty.bin")
        try Data().write(to: empty)
        let measuredEmpty = try #require(try Original.file(empty).measureAndDigest(maxSize: 1024))
        #expect(measuredEmpty.size == 0)
        #expect(measuredEmpty.digest == (try Original.data(Data()).digest()))
    }
}
