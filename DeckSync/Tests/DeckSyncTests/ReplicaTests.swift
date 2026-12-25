// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

/// Takes the steps of Spec/Replica.tla in random order on the real code and checks the same
/// properties. The model checker sees every order of a few steps, this sees long runs.
struct ReplicaTests {
    private final class World {
        let cloud = SimulatedCloud()
        let sealer = Sealer(key: VaultKey())
        var replicas: [Replica] = []
        var flights: [Int: (sent: Replica.Outgoing, result: SimulatedCloud.SaveResult?)] = [:]
        var cursors: [Int] = []
        var fetched: [Int] = []
        var truth: [DocumentKey: Document] = [:]
        let prunes: Bool
        /// Ten days pass between two steps.
        var step = 0

        init(devices: Int, prunes: Bool) async throws {
            self.prunes = prunes
            for number in 0..<devices {
                let replica = try Replica(path: ":memory:", device: UInt64(number + 1))
                try await replica.adopt(sealer)
                replicas.append(replica)
                cursors.append(0)
                fetched.append(0)
            }
        }

        var now: Date { Date(timeIntervalSince1970: Double(step) * 10 * 86_400) }
        var horizon: Date { now.addingTimeInterval(-Replica.tombstoneLifetime) }

        func tag(_ base: Data?) -> Int? { base.flatMap { Int(String(decoding: $0, as: UTF8.self)) } }
        func base(_ tag: Int) -> Data { Data(String(tag).utf8) }

        func incoming(_ name: String, _ record: SimulatedCloud.Record) throws -> Replica.Incoming {
            let (key, document) = try SealedDocument.open(record.body, as: name, with: sealer)
            return .init(name: name, key: key, document: document, base: base(record.tag))
        }

        func person(_ device: Int, _ key: DocumentKey, _ action: Int, _ step: Int) async throws {
            self.step = step
            let changes = try await replicas[device].edit(at: now) { editor in
                switch action {
                case 0: try editor.set(key, Document.content, to: Data(key.id.utf8), again: true)
                case 1:
                    guard try editor.document(key).isAlive else { return }
                    try editor.set(key, 2, to: Data("title \(step)".utf8))
                default: try editor.delete(key)
                }
            }
            for change in changes {
                truth[change.key] = (truth[change.key] ?? Document()).joined(with: change.after)
            }
        }

        func send(_ device: Int) async throws {
            guard flights[device] == nil, let name = try await replicas[device].unsentNames().first,
                let sent = try await replicas[device].outgoing(name)
            else { return }
            flights[device] = (sent, nil)
        }

        func reachServer(_ device: Int) throws {
            guard let flight = flights[device], flight.result == nil else { return }
            let body = try SealedDocument.seal(flight.sent.key, flight.sent.document, as: flight.sent.name, with: sealer)
            flights[device]?.result = cloud.save(flight.sent.name, body, base: tag(flight.sent.base))
        }

        func answer(_ device: Int) async throws {
            guard let flight = flights[device], let result = flight.result else { return }
            flights[device] = nil
            switch result {
            case .saved(let tag): try await replicas[device].confirm(flight.sent, base: base(tag))
            case .conflict(let record?): try await replicas[device].resolve(flight.sent, with: incoming(flight.sent.name, record))
            case .conflict(nil): try await replicas[device].gone([flight.sent.name], now: now)
            }
        }

        func fetch(_ device: Int) async throws {
            let changes = cloud.changes(since: cursors[device])
            let token = cloud.lastTag
            try await replicas[device].merge(changes.modified.map { try incoming($0.0, $0.1) })
            try await replicas[device].gone(changes.deleted, state: ("cloud.token", base(token)), now: now)
            cursors[device] = token
            fetched[device] = step
        }

        func hand(from: Int, to: Int, _ key: DocumentKey) async throws {
            // Also the floor of a document whose record is gone.
            let news = try await replicas[from].news(after: 0, limit: .max, size: .max).entries
            guard from != to, let document = news.first(where: { $0.key == key })?.document else { return }
            try await replicas[to].receive([(key, document)], now: now)
        }

        /// The server deletes by name, also a version that came after the last fetch.
        func prune(_ device: Int) async throws {
            guard prunes, flights[device] == nil, step - fetched[device] < 9 else { return }
            for name in try await replicas[device].expiredTombstones(before: horizon, limit: 1) { cloud.delete(name) }
        }

        func settle() async throws {
            for _ in 0..<12 {
                for device in replicas.indices {
                    while let name = try await replicas[device].unsentNames().first {
                        flights[device] = nil
                        try await send(device)
                        try reachServer(device)
                        try await answer(device)
                        if try await replicas[device].unsentNames().first == name { break }
                    }
                    try await fetch(device)
                }
            }
        }
    }

    @Test(arguments: [false, true])
    func devicesAlwaysAgreeInTheEnd(prunes: Bool) async throws {
        for seed in 0..<150 {
            var dice = Dice(seed)
            let devices = 2 + dice.roll(3)
            let world = try await World(devices: devices, prunes: prunes)
            let keys = (0..<2).map { DocumentKey(.clip, "clip \($0)") }
            for step in 1...120 {
                world.step = step
                let device = dice.roll(devices)
                let key = keys[dice.roll(keys.count)]
                switch dice.roll(20) {
                case 0...3: try await world.person(device, key, dice.roll(3), step)
                case 4...7: try await world.send(device)
                case 8...10: try world.reachServer(device)
                case 11...13: try await world.answer(device)
                case 14: world.flights[device] = nil
                case 15...17: try await world.fetch(device)
                case 18: try await world.hand(from: device, to: dice.roll(devices), key)
                default: try await world.prune(device)
                }
            }
            world.flights = [:]
            try await world.settle()

            for key in keys {
                var documents: [Document] = []
                for replica in world.replicas {
                    #expect(try await replica.unsentNames().isEmpty, "seed \(seed)")
                    documents.append(try await replica.document(key) ?? Document())
                }
                let shown = documents.map { $0.isAlive ? $0 : Document() }
                #expect(Set(shown).count == 1, "seed \(seed): \(documents)")
                let truth = world.truth[key] ?? Document()
                if let stamp = truth.field(Document.content)?.stamp, Double(stamp.milliseconds) > world.horizon.timeIntervalSince1970 * 1000 {
                    #expect(!shown.contains { !$0.isAlive }, "seed \(seed): a clip that is not old is gone")
                }
                if !truth.isAlive { #expect(shown.allSatisfy { !$0.isAlive }, "seed \(seed): a deleted clip is back") }
                if !prunes {
                    #expect(documents.allSatisfy { $0 == world.truth[key] ?? Document() }, "seed \(seed)")
                }
            }
        }
    }

    @Test func anEditDuringASaveIsNotLost() async throws {
        let world = try await World(devices: 2, prunes: false)
        let key = DocumentKey(.clip, "a")
        try await world.person(0, key, 0, 1)
        try await world.send(0)
        try world.reachServer(0)
        try await world.person(0, key, 1, 2)
        try await world.answer(0)
        #expect(try await world.replicas[0].unsentNames().count == 1)
        try await world.settle()
        #expect(try await world.replicas[1].document(key)?[2] == Data("title 2".utf8))
    }

    @Test func writingTheSameAgainSendsNothing() async throws {
        let replica = try Replica(path: ":memory:", device: 1)
        let key = DocumentKey(.clip, "a")
        let edit: @Sendable (inout Replica.Editor) throws -> Void = { try $0.set(key, 2, to: Data("t".utf8)) }
        #expect(try await replica.edit(edit).count == 1)
        #expect(try await replica.edit(edit).isEmpty)
    }

    @Test func aProjectionThatFailsChangesNothing() async throws {
        struct Failure: Error {}
        let replica = try Replica(path: ":memory:", device: 1, projection: { _, _ in throw Failure() })
        let key = DocumentKey(.clip, "a")
        await #expect(throws: Failure.self) { try await replica.edit { try $0.set(key, 1, to: Data([1])) } }
        #expect(try await replica.document(key) == nil)
    }

    /// The system ends an app that it suspends while a file in a shared folder is locked.
    @Test func aSingleWriteIsAnActivityToo() throws {
        final class Count: @unchecked Sendable { var (begun, ended) = (0, 0) }
        let count = Count()
        let database = try Database(path: ":memory:", activity: {
            count.begun += 1
            return { count.ended += 1 }
        })
        try database.execute("CREATE TABLE a(b INTEGER)")
        try database.run("INSERT INTO a VALUES(?)", 1)
        #expect(count.begun == 1 && count.ended == 1)
        try database.transaction { _ = try database.run("UPDATE a SET b = ?", 2) }
        #expect(count.begun == 2 && count.ended == 2)
    }

    @Test func anotherKeySendsEverythingAgain() async throws {
        let replica = try Replica(path: ":memory:", device: 1)
        let key = DocumentKey(.clip, "a")
        try await replica.edit { try $0.set(key, 1, to: Data([1])) }
        let first = Sealer(key: VaultKey())
        try await replica.adopt(first)
        let sent = try #require(try await replica.outgoing(first.name(of: key)))
        try await replica.confirm(sent, base: Data([1]))
        #expect(try await replica.unsentNames().isEmpty)
        let second = Sealer(key: VaultKey())
        try await replica.adopt(second)
        #expect(try await replica.unsentNames() == [second.name(of: key)])
    }

    /// Numbers of rows that are gone are not given again, and nobody who reads changes misses them.
    @Test func changesTellOfDocumentsThatAreGone() async throws {
        let sealer = Sealer(key: VaultKey())
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(sealer)
        let keys = ["a", "b"].map { DocumentKey(.clip, $0) }
        for key in keys { try await replica.edit(at: .distantPast) { try $0.set(key, 1, to: Data([1])) } }
        for name in try await replica.unsentNames() { try await replica.confirm(try #require(try await replica.outgoing(name)), base: Data([1])) }
        var place = try #require(try await replica.changes(after: 0, limit: 10).last?.sequence)
        try await replica.gone([sealer.name(of: keys[1])])
        var news = try await replica.changes(after: place, limit: 10)
        #expect(news.map(\.key) == [keys[1]])
        #expect(news[0].document.isEmpty)
        #expect(try await replica.goneIDs(.clip) == ["b"])
        place = news[0].sequence
        try await replica.edit { try $0.set(keys[1], 1, to: Data([2])) }
        news = try await replica.changes(after: place, limit: 10)
        #expect(news.map(\.key) == [keys[1]])
        #expect(news[0].document.isAlive)
        #expect(try await replica.goneIDs(.clip).isEmpty)
    }

    /// The Mac has fetched and removes an old tombstone. Meanwhile the phone copies the clip again.
    @Test func aClipThatIsCopiedWhileItsTombstoneGoesStays() async throws {
        let world = try await World(devices: 2, prunes: true)
        let key = DocumentKey(.clip, "a")
        try await world.person(0, key, 0, 1)
        try await world.person(0, key, 2, 2)
        try await world.settle()
        world.step = 40
        try await world.fetch(0)
        try await world.person(1, key, 0, 41)
        try await world.send(1)
        try world.reachServer(1)
        try await world.answer(1)
        try await world.prune(0)
        #expect(world.cloud.records.isEmpty)
        try await world.settle()
        for replica in world.replicas { #expect(try await replica.document(key)?.isAlive == true) }
    }

    /// A phone that only meets the Mac directly was away when the Mac deleted the clip, and the record of
    /// the delete is gone by now.
    @Test func aClipThatWasDeletedLongAgoDoesNotComeBack() async throws {
        let sealer = Sealer(key: VaultKey())
        let (mac, phone) = (try Replica(path: ":memory:", device: 1), try Replica(path: ":memory:", device: 2))
        try await mac.adopt(sealer)
        let key = DocumentKey(.clip, "a")
        let day = { (number: Double) in Date(timeIntervalSinceNow: (number - 200) * 86_400) }
        try await mac.edit(at: day(1)) { try $0.set(key, 1, to: Data([1])) }
        let old = try #require(try await mac.document(key))
        try await phone.receive([(key, old)])
        try await mac.edit(at: day(2)) { try $0.delete(key) }
        let sent = try #require(try await mac.outgoing(sealer.name(of: key)))
        try await mac.confirm(sent, base: Data([1]))
        try await mac.gone([sealer.name(of: key)])
        #expect(try await mac.document(key) == nil)

        try await mac.receive([(key, old)])
        #expect(try await mac.document(key)?.isAlive != true, "the clip is back")
        let news = try #require(try await mac.news(after: 0, limit: 9, size: .max).entries.first)
        #expect(news.document.floor > old.newest)
        try await phone.receive([(news.key, news.document)])
        #expect(try await phone.document(key)?.isAlive == false, "the phone still has it")

        // A third device hears of the delete and has nothing to show or to send.
        let third = try Replica(path: ":memory:", device: 3)
        try await third.adopt(sealer)
        #expect(try await third.receive([(news.key, news.document)]).isEmpty)
        #expect(try await third.unsentNames().isEmpty)
        #expect(try await third.goneIDs(.clip) == ["a"])
        try await third.receive([(key, old)])
        #expect(try await third.document(key)?.isAlive != true)

        // Copied again it is back everywhere.
        try await mac.edit { try $0.set(key, 1, to: Data([1]), again: true) }
        let again = try #require(try await mac.document(key))
        try await third.receive([(key, again)])
        #expect(try await third.document(key)?.isAlive == true)
    }

    /// iCloud tells a device what it has sent itself. Nobody who reads changes hears of it again.
    @Test func theSameVersionAgainIsNoNews() async throws {
        let sealer = Sealer(key: VaultKey())
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(sealer)
        let key = DocumentKey(.clip, "a")
        try await replica.edit { try $0.set(key, 1, to: Data([1])) }
        let sent = try #require(try await replica.outgoing(sealer.name(of: key)))
        try await replica.confirm(sent, base: Data([1]))
        let place = try #require(try await replica.changes(after: 0, limit: 9).last?.sequence)
        try await replica.merge([.init(name: sent.name, key: key, document: sent.document, base: Data([2]))])
        #expect(try await replica.changes(after: place, limit: 9).isEmpty)
        #expect(try await replica.unsentNames().isEmpty)
        try await replica.edit { try $0.set(key, 2, to: Data([2])) }
        #expect(try await replica.outgoing(sent.name)?.base == Data([2]))
    }

    @Test func pruningFindsOldTombstonesAmongManyNewOnes() async throws {
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(Sealer(key: VaultKey()))
        for (name, count, days) in [("old", 250, 200.0), ("a new", 300, 10.0)] {
            try await replica.edit(at: Date(timeIntervalSinceNow: -days * 86_400)) { editor in
                for number in 0..<count {
                    let key = DocumentKey(.clip, "\(name) \(number)")
                    try editor.set(key, 1, to: Data([1]))
                    try editor.delete(key)
                }
            }
        }
        for name in try await replica.unsentNames() { try await replica.confirm(try #require(try await replica.outgoing(name)), base: Data([1])) }
        let horizon = Date(timeIntervalSinceNow: -Replica.tombstoneLifetime)
        #expect(try await replica.expiredTombstones(before: horizon, limit: 200).count == 200)
        #expect(try await replica.expiredTombstones(before: horizon, limit: .max).count == 250)
    }

    /// A clip that was renamed after it was deleted, on a device that had not heard of the delete yet, keeps
    /// its title. It goes all the same, however long the title is.
    @Test func aTombstoneWithALongTitleIsPruned() async throws {
        let replica = try Replica(path: ":memory:", device: 1)
        let sealer = Sealer(key: VaultKey())
        try await replica.adopt(sealer)
        let (deleted, alive) = (DocumentKey(.clip, "deleted"), DocumentKey(.clip, "alive"))
        try await replica.edit(at: Date(timeIntervalSinceNow: -200 * 86_400)) { editor in
            try editor.set(deleted, Document.content, to: Data([1]))
            try editor.delete(deleted)
            try editor.set(deleted, Clip.Field.title, to: Data(String(repeating: "a", count: 200).utf8))
            try editor.set(alive, Document.content, to: Data([1]))
        }
        for name in try await replica.unsentNames() { try await replica.confirm(try #require(try await replica.outgoing(name)), base: Data([1])) }
        #expect(try await replica.document(deleted)?.isAlive == false)
        let horizon = Date(timeIntervalSinceNow: -Replica.tombstoneLifetime)
        #expect(try await replica.expiredTombstones(before: horizon, limit: 9) == [sealer.name(of: deleted)])
    }

    /// A process without the key writes rows without names.
    @Test func whatAnExtensionSavedIsSentByTheRunningApp() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        let sealer = Sealer(key: VaultKey())
        let app = try Replica(path: path, device: 1)
        try await app.adopt(sealer)
        let share = try Replica(path: path, device: 1)
        let key = DocumentKey(.clip, "a")
        try await share.edit { try $0.set(key, 1, to: Data([1])) }
        #expect(try await app.unsentNames() == [sealer.name(of: key)])
    }

    private static var oversizedPicture: Document {
        let content = Clip.Content(kind: .image, type: "public.png", text: "", blob: .init(size: CloudBlobs.sizeLimit + 1))
        var document = Document()
        document.set(Clip.Field.content, to: content.encoded(), at: Stamp(time: 1, device: 2))
        return document
    }

    @Test func aConflictWithAnUnsupportedLayoutIsDeferred() async throws {
        let replica = try Replica(path: ":memory:", device: 1)
        let sealer = Sealer(key: VaultKey())
        try await replica.adopt(sealer)
        let key = DocumentKey(.clip, "picture")
        try await replica.edit { try $0.set(key, 1, to: Data([1])) }
        let sent = try #require(try await replica.outgoing(sealer.name(of: key)))
        let server = Replica.Incoming(name: sent.name, key: key, document: Self.oversizedPicture, base: Data([2]))
        await #expect(throws: Replica.UnsupportedLayout.self) { try await replica.resolve(sent, with: server) }
        let pending = try #require(try await replica.outgoing(sent.name))
        #expect(pending.document == sent.document && pending.base == sent.base)
        try await replica.confirm(sent, base: Data([3]))
        #expect(try await replica.resolve(sent, with: server).isEmpty)
    }

    @Test func aRejectedLayoutKeepsTheNearbyPrefixOpen() async throws {
        let replica = try Replica(path: ":memory:", device: 1)
        let (pipe, _) = Pipe.pair(.network)
        let exchange = Exchange(replica, with: "peer", over: NearbyConnection(pipe, profile: .quick), original: { _ in nil })
        let place = Replica.Place(run: 1, last: 2, upTo: 2)
        let picture = DocumentKey(.clip, "picture"), text = DocumentKey(.clip, "text")
        let invalid = Self.oversizedPicture
        var valid = Document()
        valid.set(Clip.Field.content, to: Clip.Content(kind: .text, type: "", text: "ok").encoded(), at: Stamp(time: 2, device: 2))
        let digests = [Replica.digest(picture, invalid), Replica.digest(text, valid)]
        #expect(try await exchange.missing(digests) == Data([3]))
        let result = try await exchange.receive([(picture, invalid), (text, valid)], place: place, reporting: true)
        #expect(result.changed && result.accepted == nil)
        #expect(result.stored == [digests[1]])
        #expect(try await replica.document(picture) == nil)
        #expect(try await replica.document(text) == valid)
        #expect(try await exchange.missing(digests) == Data([1]))

        var rename = Document()
        rename.set(Clip.Field.title, to: Data("title".utf8), at: Stamp(time: 3, device: 2))
        let next = Replica.Place(run: 1, last: 3, upTo: 3)
        let later = try await exchange.receive([(text, rename)], place: next, reporting: true)
        let saved = try #require(try await replica.document(text))
        #expect(saved == valid.joined(with: rename))
        #expect(later.stored == [Replica.digest(text, saved)])
        #expect(later.accepted == nil)
        #expect(try await exchange.receive([], place: next).accepted == nil)
        #expect(try await replica.seen("peer") == nil)
    }

    @Test func aDamagedRecordIsReplaced() async throws {
        let sealer = Sealer(key: VaultKey())
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(sealer)
        let key = DocumentKey(.clip, "a")
        try await replica.edit { try $0.set(key, 1, to: Data([1])) }
        let sent = try #require(try await replica.outgoing(sealer.name(of: key)))
        try await replica.replace(sent, base: Data([7]))
        #expect(try await replica.outgoing(sent.name)?.base == Data([7]))
        try await replica.confirm(sent, base: Data([8]))
        #expect(try await replica.outgoing(sent.name)?.base == Data([7]), "an old answer counted")
    }

    @Test func twoProcessesNeverGiveTheSameStamp() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path
        defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
        let app = try Replica(path: path, device: 1)
        let share = try Replica(path: path, device: 1)
        var stamps: Set<Stamp> = []
        for round in 0..<20 {
            for replica in [app, share] {
                let key = DocumentKey(.clip, "\(round)")
                let changes = try await replica.edit(at: .distantPast) { try $0.set(key, 1, to: Data([1]), again: true) }
                for change in changes { #expect(stamps.insert(change.after.newest).inserted) }
            }
        }
        #expect(stamps.count == 40)
    }

    /// A clip that came directly, from a device that may have no iCloud. Its data may have to go from here.
    @Test func dataOfClipsFromNearbyIsNoticed() async throws {
        let (phone, mac) = (try Replica(path: ":memory:", device: 1), try Replica(path: ":memory:", device: 2))
        try await mac.adopt(Sealer(key: VaultKey()))
        func bring(_ clip: Clip) async throws {
            try await phone.edit { try $0.write(clip, copied: true) }
            let key = DocumentKey(.clip, clip.id)
            try await mac.receive([(key, try #require(try await phone.document(key)))])
        }
        try await mac.edit { try $0.write(Clip(id: "own", content: .init(kind: .image, type: "", text: "", blob: .init(size: 1)), used: Date()), copied: true) }
        try await bring(Clip(id: "text", content: .init(kind: .text, type: "", text: "a"), used: Date()))
        #expect(try await !mac.hasLateBlobs())
        try await bring(Clip(id: "picture", content: .init(kind: .image, type: "", text: "", blob: .init(size: 1)), used: Date()))
        #expect(try await mac.hasLateBlobs())
    }

    /// A remote device whose clock is far in the future cannot overwrite clips, poison the local persistent
    /// hybrid clock, or create tombstones that never expire.
    @Test func farFutureRemoteDocumentsAreIgnoredAndCannotPoisonTheClock() async throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let year2100 = Date(timeIntervalSince1970: 4_102_444_800)
        let sealer = Sealer(key: VaultKey())
        let (healthy, broken) = (try Replica(path: ":memory:", device: 1), try Replica(path: ":memory:", device: 2))
        try await healthy.adopt(sealer)
        let key = DocumentKey(.clip, "important")
        let token = Data("tok-1".utf8)

        // Healthy device writes valid content at real time.
        try await healthy.edit(at: now) { try $0.set(key, Document.content, to: Data("real".utf8), again: true) }
        let beforeClock = try #require(try await healthy.document(key)?.newest)

        // Broken-clock device writes and deletes in year 2100.
        try await broken.edit(at: year2100) { try $0.set(key, Document.content, to: Data("future".utf8), again: true) }
        let futureWrite = try #require(try await broken.document(key))
        try await broken.edit(at: year2100.addingTimeInterval(10)) { try $0.delete(key) }
        let futureDelete = try #require(try await broken.document(key))

        // Nearby `receive` ignores both and keeps healthy content & clock intact.
        #expect(try await healthy.receive([(key, futureWrite)], now: now).isEmpty)
        #expect(try await healthy.receive([(key, futureDelete)], now: now).isEmpty)
        #expect(try await healthy.document(key)?[Document.content] == Data("real".utf8))

        // Cloud `merge` ignores both while still committing the sync state (change token) so pull progresses.
        let merged = try await healthy.merge(
            [.init(name: sealer.name(of: key), key: key, document: futureDelete, base: Data([9]))],
            state: ("cloud.token", token), now: now)
        #expect(merged.isEmpty)
        #expect(try await healthy.state("cloud.token") == token)
        #expect(try await healthy.document(key)?[Document.content] == Data("real".utf8))

        // Subsequent local edit uses real time rather than year 2100.
        try await healthy.edit(at: now.addingTimeInterval(5)) { try $0.set(key, Clip.Field.title, to: Data("renamed".utf8)) }
        let afterClock = try #require(try await healthy.document(key)?.newest)
        #expect(afterClock > beforeClock)
        #expect(afterClock.milliseconds < UInt64(now.addingTimeInterval(60).timeIntervalSince1970 * 1000))

        // A slight skew within tolerance (+1 hour) is still accepted and observed.
        let slightlyAhead = try Replica(path: ":memory:", device: 3)
        let aheadTime = now.addingTimeInterval(3600)
        try await slightlyAhead.edit(at: aheadTime) { try $0.set(key, Clip.Field.title, to: Data("ahead".utf8)) }
        let aheadDoc = try #require(try await slightlyAhead.document(key))
        #expect(try await !healthy.receive([(key, aheadDoc)], now: now).isEmpty)
        #expect(try await healthy.document(key)?[Clip.Field.title] == Data("ahead".utf8))
    }

    /// When a nearby page contains a document rejected for clock drift, `seen.<peer>` must not advance past it
    /// so correcting the local clock and reconnecting recovers the missed update.
    @Test func nearbyCheckpointDoesNotAdvancePastClockRejectedDocuments() async throws {
        let laggingNow = Date(timeIntervalSince1970: 1_760_000_000)
        let realNow = laggingNow.addingTimeInterval(48 * 3600)
        let (lagging, peer) = (try Replica(path: ":memory:", device: 1), try Replica(path: ":memory:", device: 2))
        let key = DocumentKey(.clip, "missed-until-ntp")
        try await peer.edit(at: realNow) { try $0.set(key, Document.content, to: Data("hello".utf8), again: true) }
        let doc = try #require(try await peer.document(key))
        let place = try #require(try await peer.place(upTo: peer.lastSequence()))

        // While clock is 48h behind, the doc is rejected and the peer checkpoint does NOT advance.
        let rejected = try await lagging.receive([(key, doc)], upTo: ("peer", place), now: laggingNow)
        #expect(rejected.changes.isEmpty)
        #expect(try await lagging.seen("peer") == nil)
        #expect(try await lagging.document(key) == nil)

        // After the clock is corrected, replaying the same page applies the clip and advances the checkpoint.
        let accepted = try await lagging.receive([(key, doc)], upTo: ("peer", place), now: realNow)
        #expect(!accepted.changes.isEmpty)
        #expect(try await lagging.seen("peer") == place)
        #expect(try await lagging.document(key)?[Document.content] == Data("hello".utf8))

        // Split pages / backlog catch-up: rejecting a future doc in chunk 1 (place == nil) must latch on `Exchange`
        // so a trailing empty `place` confirmation or later acceptable chunk does not advance `seen.<peer>`.
        let lagging2 = try Replica(path: ":memory:", device: 3)
        let (pipeA, _) = Pipe.pair(.network)
        let connection = NearbyConnection(pipeA, profile: .quick)
        let exchange = Exchange(lagging2, with: "peer", over: connection, original: { _ in nil })
        _ = try await exchange.missing([Replica.digest(key, doc)])
        _ = try await exchange.receive([(key, doc)], place: nil, now: laggingNow)
        _ = try await exchange.receive([], place: place, now: laggingNow)
        #expect(try await lagging2.seen("peer") == nil)
        #expect(try await lagging2.document(key) == nil)
        // Rejected digest was not cached as known, so an offer on the same connection still asks for it.
        #expect(try await exchange.missing([Replica.digest(key, doc)]) == Data([1]))

        let text = DocumentKey(.clip, "on-time")
        var valid = Document()
        valid.set(Clip.Field.content, to: Clip.Content(kind: .text, type: "", text: "ok").encoded(), at: Stamp(time: 1, device: 2))
        let later = try await exchange.receive([(text, valid)], place: place, now: laggingNow, reporting: true)
        #expect(later.stored == [Replica.digest(text, valid)])
        #expect(later.accepted == nil)
        #expect(try await lagging2.seen("peer") == nil)

        // Reconnecting with a corrected clock applies the document and advances `seen.<peer>`.
        let exchange2 = Exchange(lagging2, with: "peer", over: connection, original: { _ in nil })
        _ = try await exchange2.receive([(key, doc)], place: nil, now: realNow)
        _ = try await exchange2.receive([], place: place, now: realNow)
        #expect(try await lagging2.seen("peer") == place)
        #expect(try await lagging2.document(key)?[Document.content] == Data("hello".utf8))
    }
}
