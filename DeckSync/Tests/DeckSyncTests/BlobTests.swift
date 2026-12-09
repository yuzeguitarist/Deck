// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import Foundation
import Testing

@testable import DeckSync

/// Takes the steps of Spec/Blobs.tla in random order on the real code.
struct BlobTests {
    private static let id = "picture"
    private static let key = DocumentKey(.clip, id)

    private static func picture(at step: Int) -> Clip {
        let content = Clip.Content(kind: .image, type: "public.png", text: "", length: 10, blob: .init(size: 10))
        return Clip(id: id, content: content, used: date(step))
    }

    private static func date(_ step: Int) -> Date { Date(timeIntervalSinceNow: Double(step) - 10_000) }

    private final class World {
        let sealer = Sealer(key: VaultKey())
        var replicas: [Replica] = []
        var sending: [Int: Replica.BlobTask] = [:]
        /// What is in iCloud: the document, and the data by the name of its record.
        var server = Document()
        var tag = 0
        var store: Set<String> = []

        init(devices: Int) async throws {
            for number in 0..<devices {
                let replica = try Replica(path: ":memory:", device: UInt64(number + 1))
                try await replica.adopt(sealer)
                replicas.append(replica)
            }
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
            try await replicas[device].blobTasks().first { $0.action == action }
        }

        func end(_ device: Int, isAnswered: Bool) async throws {
            guard let task = sending.removeValue(forKey: device) else { return }
            store.insert(sealer.name(of: task.blob))
            if isAnswered { try await replicas[device].finish(task) }
        }

        func clean(_ device: Int) async throws {
            guard sending[device] == nil, let task = try await task(device, .delete) else { return }
            store.remove(sealer.name(of: task.blob))
            try await replicas[device].finish(task)
        }

        func settle() async throws {
            for _ in 0..<6 {
                for device in replicas.indices {
                    try await end(device, isAnswered: true)
                    try await meet(device)
                    while let task = try await task(device, .upload) {
                        sending[device] = task
                        try await end(device, isAnswered: true)
                    }
                    while try await task(device, .delete) != nil { try await clean(device) }
                }
            }
        }
    }

    @Test func theDataOfTheClipIsThereAndNothingElse() async throws {
        for seed in 0..<400 {
            var dice = Dice(seed)
            let world = try await World(devices: 2 + dice.roll(2))
            for step in 1...60 {
                let device = dice.roll(world.replicas.count)
                let replica = world.replicas[device]
                switch dice.roll(12) {
                case 0: try await replica.edit(at: Self.date(step)) { try $0.write(Self.picture(at: step), copied: true) }
                case 1 where dice.chance(60): try await replica.edit(at: Self.date(step)) { try $0.delete(Self.key) }
                case 2...4: try await world.meet(device)
                case 5...6: if world.sending[device] == nil { world.sending[device] = try await world.task(device, .upload) }
                case 7...8: try await world.end(device, isAnswered: dice.chance(70))
                case 9: world.sending[device] = nil
                case 10:
                    let other = world.replicas[dice.roll(world.replicas.count)]
                    if other !== replica, let document = try await other.document(Self.key) { try await replica.receive([(Self.key, document)]) }
                default: try await world.clean(device)
                }
            }
            try await world.settle()
            var wanted: Set<String> = []
            for replica in world.replicas {
                #expect(try await replica.blobTasks().isEmpty, "seed \(seed)")
                if let blob = try await replica.blob(of: Self.id) { wanted.insert(world.sealer.name(of: blob)) }
            }
            #expect(world.store == wanted, "seed \(seed)")
        }
    }

    /// A record of the data must never be taken for the record of the clip.
    @Test func dataAndClipsHaveDifferentNames() async throws {
        let sealer = Sealer(key: VaultKey())
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(sealer)
        try await replica.edit { try $0.write(Self.picture(at: 1), copied: true) }
        let first = try #require(try await replica.blob(of: Self.id))
        #expect(sealer.name(of: first) != sealer.name(of: Self.key))
        try await replica.edit { try $0.write(Self.picture(at: 2), copied: true) }
        let second = try #require(try await replica.blob(of: Self.id))
        #expect(sealer.name(of: first) != sealer.name(of: second))
        #expect(try await Set(replica.blobTasks()) == [.init(blob: first, action: .delete), .init(blob: second, action: .upload)])
    }

    /// After a purge, a new key or another account iCloud has no data at all.
    @Test func originalsAreSentAgainToAnEmptyCloud() async throws {
        let first = Sealer(key: VaultKey())
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(first)
        try await replica.edit { try $0.write(Self.picture(at: 1), copied: true) }
        let upload = try #require(try await replica.blobTasks().first)
        for change in [{ try await replica.forgetCloud() }, { try await replica.adopt(Sealer(key: VaultKey())) }] {
            try await replica.finish(upload)
            #expect(try await replica.blobTasks().isEmpty)
            try await change()
            #expect(try await replica.blobTasks() == [upload])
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
        #expect(try await replica.blobTasks() == [.init(blob: upload.blob, action: .delete)])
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
        #expect(try await Set(replica.blobTasks()) == [.init(blob: old, action: .delete), .init(blob: new, action: .upload)])
    }

    /// Sync was turned off before everything was sent. The new replica finds out what is missing.
    @Test func missingDataIsSentAgainUnlessTheClipHasChanged() async throws {
        let sealer = Sealer(key: VaultKey())
        let (old, replica) = (try Replica(path: ":memory:", device: 1), try Replica(path: ":memory:", device: 1))
        try await old.edit(at: Self.date(1)) { try $0.write(Self.picture(at: 1), copied: true) }
        try await replica.adopt(sealer)
        let document = try #require(try await old.document(Self.key))
        try await replica.merge([.init(name: sealer.name(of: Self.key), key: Self.key, document: document, base: Data([1]))])
        #expect(try await replica.blobTasks().isEmpty)
        let missing = try await replica.blobs()
        try await replica.sendAgain(missing)
        #expect(try await replica.blobTasks() == missing.map { .init(blob: $0, action: .upload) })
        try await replica.edit { try $0.delete(Self.key) }
        try await replica.sendAgain(missing)
        #expect(try await replica.blobTasks() == missing.map { .init(blob: $0, action: .delete) })
    }

    /// A record that could not be looked up is not taken to be in iCloud. The search ends without an answer,
    /// so it is not marked as done and starts again later.
    @Test func aLookupThatFailedIsNoAnswer() throws {
        let sealer = Sealer(key: VaultKey())
        let blobs = (1...5).map { Replica.Blob(id: "clip \($0)", stamp: Stamp(time: UInt64($0), device: 1)) }
        let ids = blobs.map { CKRecord.ID(recordName: sealer.name(of: $0), zoneID: CloudZones(sealer.key.id).blobs) }
        let part = Dictionary(uniqueKeysWithValues: zip(ids, blobs))
        func found(_ index: Int, suite: Int) -> Result<CKRecord, any Error> {
            let record = CKRecord(recordType: "Blob", recordID: ids[index])
            record["suite"] = suite
            return .success(record)
        }
        let current = Int(sealer.suite.rawValue)
        var results: [CKRecord.ID: Result<CKRecord, any Error>] = [
            ids[0]: found(0, suite: current), ids[1]: found(1, suite: current - 1), ids[2]: .failure(CKError(.unknownItem)),
            ids[3]: .failure(CKError(.zoneNotFound)), ids[4]: found(4, suite: current),
        ]
        #expect(try Set(CloudBlobs.missing(part, by: results, suite: sealer.suite)) == Set(blobs[1...3]))
        results[ids[4]] = .failure(CKError(.serviceUnavailable))
        #expect(throws: CKError.self) { try CloudBlobs.missing(part, by: results, suite: sealer.suite) }
        results[ids[4]] = nil
        #expect(throws: CKError.self) { try CloudBlobs.missing(part, by: results, suite: sealer.suite) }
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
}
