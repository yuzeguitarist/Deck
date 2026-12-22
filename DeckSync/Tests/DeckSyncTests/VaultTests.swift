// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import Foundation
import Testing

@testable import DeckSync

/// Spec/Vault.tla and Spec/Switch.tla on the real code. iCloud and its keychain are in memory.
struct VaultTests {
    /// iCloud: the claim, and zones for every key.
    private final class Cloud: KeyClaim, VaultZones, @unchecked Sendable {
        struct Offline: Error {}

        private let lock = NSLock()
        private var claim: VaultClaim?
        private var versions: UInt8 = 0
        /// Everything that was ever written into the record.
        private(set) var records: [VaultClaim] = []
        private var zones: [VaultKey.ID: SimulatedCloud] = [:]
        private(set) var blobs: [VaultKey.ID: Set<String>] = [:]
        /// How many requests from now on go through, but their answer is lost.
        var lostAnswers = 0
        /// What others do at the last moment, when somebody has read an old zone and is about to delete it.
        var beforeDelete: () async throws -> Void = {}

        /// The answer after so many is lost.
        var answersBeforeLoss: Int?

        private func answer<T>(_ work: () throws -> T) throws -> T {
            try lock.withLock {
                let result = try work()
                if let left = answersBeforeLoss {
                    answersBeforeLoss = left > 0 ? left - 1 : nil
                    if left == 0 { throw Offline() }
                }
                guard lostAnswers == 0 else {
                    lostAnswers -= 1
                    throw Offline()
                }
                return result
            }
        }

        private func save(_ new: VaultClaim) -> VaultClaim {
            versions += 1
            var saved = new
            saved.version = Data([versions])
            claim = saved
            records.append(saved)
            return saved
        }

        var counts: VaultClaim? { lock.withLock { claim } }
        func current() async throws -> VaultClaim? { try answer { claim } }
        func create(_ new: VaultClaim) async throws -> VaultClaim { try answer { claim ?? save(new) } }
        func replace(_ old: VaultClaim, with new: VaultClaim) async throws -> VaultClaim? { try answer { claim?.version == old.version ? save(new) : nil } }

        func restore(_ new: VaultClaim) async throws -> VaultClaim { try answer { save(new) } }

        /// Somebody else is in the iCloud account.
        func forge(_ new: VaultClaim?) { lock.withLock { if let new { _ = save(new) } else { claim = nil } } }

        func zone(_ key: VaultKey.ID) -> SimulatedCloud? { lock.withLock { zones[key] } }

        func makeZone(_ key: VaultKey.ID) { lock.withLock { if zones[key] == nil { zones[key] = SimulatedCloud() } } }

        var keysWithZones: Set<VaultKey.ID> { lock.withLock { Set(zones.keys) } }

        func putBlob(_ name: String, _ key: VaultKey.ID) { _ = lock.withLock { blobs[key, default: []].insert(name) } }

        /// Records of old zones do not come, for example because the connection ends while they are read.
        var losesRecords = false

        /// Gives the records to what CloudVaultZones uses, as CloudKit does.
        func documents(of key: VaultKey, since token: Data?) async throws -> VaultPage? {
            guard let zone = zone(key.id) else { return nil }
            let last = token.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
            let isLost = lock.withLock { losesRecords }
            var results: [CKRecord.ID: Result<CKRecord, any Error>] = [:]
            for (name, stored) in zone.changes(since: last).modified {
                let record = CKRecord(recordType: CloudLink.recordType, recordID: CKRecord.ID(recordName: name, zoneID: CloudZones(key.id).documents))
                record["body"] = stored.body
                results[record.recordID] = isLost ? .failure(CKError(.networkFailure)) : .success(record)
            }
            let (documents, unreadable) = try CloudVaultZones.contents(results, with: Sealer(key: key))
            return VaultPage(documents: documents, unreadable: unreadable, token: Data(String(zone.lastTag).utf8), isLast: true)
        }

        /// How many of the next deletes leave the zone of blobs, as when iCloud is busy with it.
        var failingDeletes = 0

        /// Answers for every zone of the key, as CloudKit does.
        func delete(_ key: VaultKey.ID) async throws {
            try await beforeDelete()
            let ids = CloudZones(key)
            let results = lock.withLock {
                let isBusy = failingDeletes > 0
                failingDeletes = max(0, failingDeletes - 1)
                func gone(_ wasThere: Bool) -> Result<Void, any Error> { wasThere ? .success(()) : .failure(CKError(.zoneNotFound)) }
                var results = [ids.documents: gone(zones.removeValue(forKey: key) != nil), ids.relay: gone(false)]
                results[ids.blobs] = isBusy ? .failure(CKError(.zoneBusy)) : gone(blobs.removeValue(forKey: key) != nil)
                return results
            }
            try CloudVaultZones.checkDeleted(ids.all, results)
        }
    }

    /// iCloud Keychain brings a key to the other devices later.
    private final class Chain: KeyStore, @unchecked Sendable {
        final class Account: @unchecked Sendable {
            let lock = NSLock()
            var keys: [VaultKey.ID: VaultKey] = [:]
            /// Everything that was ever in it.
            var all: Set<VaultKey.ID> = []

            /// From another device, or from somebody else.
            func add(_ key: VaultKey) throws {
                lock.withLock {
                    keys[key.id] = key
                    all.insert(key.id)
                }
            }
        }

        private let account: Account
        private var here: [VaultKey.ID: VaultKey] = [:]
        init(_ account: Account) { self.account = account }

        func keys() throws -> [VaultKey] { account.lock.withLock { Array(here.values) } }
        func add(_ key: VaultKey) throws {
            account.lock.withLock {
                (here[key.id], account.keys[key.id]) = (key, key)
                account.all.insert(key.id)
            }
        }
        func remove(_ id: VaultKey.ID) throws { account.lock.withLock { (here[id], account.keys[id]) = (nil, nil) } }
        func sync() { account.lock.withLock { here = account.keys } }
        func forget() { account.lock.withLock { here = [:] } }
    }

    private final class Member {
        let number: Int
        let replica: Replica
        let chain: Chain
        let secrets = SecretBox()
        let cloud: Cloud
        var vault: Vault
        var key: VaultKey?
        var checked: Date?
        var cursor = 0
        /// Pictures that this device has itself.
        var originals: Set<String> = []

        init(_ number: Int, _ cloud: Cloud, _ account: Chain.Account) throws {
            self.number = number
            self.cloud = cloud
            replica = try Replica(path: ":memory:", device: UInt64(number + 1))
            chain = Chain(account)
            vault = Vault(keys: VaultKeyring(shared: chain, own: secrets), claim: cloud, zones: cloud, replica: replica)
        }

        /// The app starts again with what is stored.
        func restart() {
            vault = Vault(keys: VaultKeyring(shared: chain, own: secrets), claim: cloud, zones: cloud, replica: replica)
            (key, checked) = (nil, nil)
        }

        /// What CloudLink does when it starts or has not looked for a while.
        func check(_ now: Date) async throws {
            switch try await vault.check(now: now) {
            case .open(let new):
                if key != new {
                    key = new
                    cursor = 0
                    try await replica.adopt(Sealer(key: new))
                }
                checked = now
                cloud.makeZone(new.id)
            case .waiting, .needsPairing: (key, checked) = (nil, nil)
            // It keeps its key and writes nothing.
            case .changed: checked = nil
            }
        }

        func mayWrite(_ now: Date) -> Bool { checked.map { now.timeIntervalSince($0) < Vault.checkInterval } ?? false }

        func fetch() async throws {
            guard let key, let zone = cloud.zone(key.id) else { return }
            let changes = zone.changes(since: cursor)
            try await replica.merge(try changes.modified.map { try incoming($0.0, $0.1, key) })
            cursor = zone.lastTag
        }

        private func incoming(_ name: String, _ record: SimulatedCloud.Record, _ key: VaultKey) throws -> Replica.Incoming {
            let (document, content) = try SealedDocument.open(record.body, as: name, with: Sealer(key: key))
            return .init(name: name, key: document, document: content, base: Data(String(record.tag).utf8))
        }

        func send(_ now: Date, limit: Int) async throws {
            guard let key, mayWrite(now), let zone = cloud.zone(key.id) else { return }
            let sealer = Sealer(key: key)
            for name in try await replica.unsentNames(.later, limit: limit) {
                guard let outgoing = try await replica.outgoing(name) else { continue }
                let base = outgoing.base.flatMap { Int(String(decoding: $0, as: UTF8.self)) }
                switch zone.save(name, try SealedDocument.seal(outgoing.key, outgoing.document, as: name, with: sealer), base: base) {
                case .saved(let tag): try await replica.confirm(outgoing, base: Data(String(tag).utf8))
                case .conflict(let record?): try await replica.resolve(outgoing, with: incoming(name, record, key))
                case .conflict(nil): break
                }
            }
            for task in try await replica.blobTasks(limit: limit) {
                let name = task.blob.id
                var isOld = false
                for old in try await vault.oldKeys() where cloud.blobs[old.id]?.contains(name) == true { isOld = true }
                if originals.contains(name) || isOld { cloud.putBlob(name, key.id) }
                try await replica.finish(task)
            }
        }
    }

    private final class World {
        let cloud = Cloud()
        let account = Chain.Account()
        let members: [Member]
        var now = Date(timeIntervalSince1970: 1_000_000)
        var clips: Set<String> = []
        private var keys: [VaultKey.ID: VaultKey] = [:]
        var everyKey: [VaultKey.ID: VaultKey] = [:]

        init(devices: Int) throws {
            let (cloud, account) = (cloud, account)
            members = try (0..<devices).map { try Member($0, cloud, account) }
        }

        func copy(_ member: Member, _ number: Int) async throws {
            let id = "clip \(number)"
            clips.insert(id)
            member.originals.insert(id)
            let date = now
            try await member.replica.edit(at: date) { try $0.write(Clip(id: id, content: .init(kind: .image, type: "", text: "", blob: .init(size: 1)), used: date), copied: true) }
        }

        /// Over a direct connection between devices that know each other.
        func hand(_ from: Member, _ to: Member) async throws {
            guard let key = from.key, from.checked != nil, try await from.vault.known()?.mode == .pairedOnly else { return }
            let former = try await from.vault.oldKeys() + from.vault.formerKeys(now: now)
            if try await to.vault.take(VaultOffer(key: key, former: former)) { try? await to.check(now) }
        }

        func settle(isHandedOn: Bool = true) async throws {
            for _ in 0..<40 {
                now += Vault.checkInterval / 2
                for member in members {
                    member.chain.sync()
                    try? await member.check(now)
                    if isHandedOn { for other in members where other !== member { try await hand(other, member) } }
                    try await member.fetch()
                    try await member.send(now, limit: 100)
                    _ = try? await member.vault.tidy(now: now)
                }
            }
        }

        func expectTheRules(_ context: String) async throws {
            guard let claim = cloud.counts else { return }
            for member in members { if let key = member.key { keys[key.id] = key } }

            // A device that has saved everything can be lost: others find it with the key that counts, or with
            // one that was not cleared away.
            let reachable = Set(([claim.key] + claim.old).flatMap { cloud.zone($0)?.records.keys.map { $0 } ?? [] })
            for member in members {
                guard let key = member.key else { continue }
                let unsent = Set(try await member.replica.unsentNames(.later))
                for id in try await member.replica.documents(.clip).map(\.0) where !unsent.contains(Sealer(key: key).name(of: id)) {
                    let names = keys.values.map { Sealer(key: $0).name(of: id) }
                    #expect(!reachable.isDisjoint(with: names), "\(context): \(id.id) is saved on device \(member.number), and nobody finds it")
                }
            }
            let held = try members.contains { try VaultKeyring(shared: $0.chain, own: $0.secrets).key(claim.key) != nil }
            #expect(held, "\(context): nobody has the key that counts")
            if claim.mode == .pairedOnly, account.all.contains(claim.key) {
                var isWished = false
                for member in members { if try await member.vault.wish() == .automatic { isWished = true } }
                #expect(isWished, "\(context): the key was in iCloud Keychain")
            }
        }
    }

    // MARK: The first key

    @Test func devicesThatStartTogetherUseOneKey() async throws {
        for _ in 0..<60 {
            let world = try World(devices: 4)
            let (members, now) = (world.members, world.now)
            nonisolated(unsafe) let shared = members
            await withTaskGroup(of: Void.self) { group in
                for index in members.indices { group.addTask { try? await shared[index].check(now) } }
            }
            #expect(members.count { $0.key != nil } >= 1)
            for member in members {
                member.chain.sync()
                try await member.check(now)
            }
            #expect(Set(members.compactMap { $0.key?.id }).count == 1 && members.allSatisfy { $0.key != nil })
        }
    }

    @Test func aKeyThatWasNotClaimedIsUsedAgain() async throws {
        let world = try World(devices: 1)
        let left = VaultKey()
        try world.members[0].chain.add(left)
        try await world.members[0].check(world.now)
        #expect(world.members[0].key == left)
    }

    // MARK: Another key

    @Test func theKeyLeavesICloudKeychain() async throws {
        let world = try World(devices: 2)
        try await world.settle()
        let (mac, phone) = (world.members[0], world.members[1])
        try await world.copy(mac, 1)
        try await world.copy(phone, 2)
        try await world.settle()
        let first = try #require(mac.key)
        #expect(phone.key == first && world.account.keys.keys.contains(first.id))

        try await mac.vault.ask(for: .pairedOnly)
        try await mac.check(world.now)
        let second = try #require(mac.key)
        #expect(second != first && world.cloud.counts?.mode == .pairedOnly && world.cloud.counts?.old == [first.id])

        // The phone does not get it through iCloud, and says so.
        phone.chain.sync()
        #expect(try await phone.vault.check(now: world.now) == .needsPairing(second.id))
        try await world.copy(phone, 3)
        try await world.settle(isHandedOn: false)
        #expect(phone.key == nil)
        // The Mac has finished meanwhile: nothing is left of the old key.
        #expect(world.cloud.counts?.old == [] && world.cloud.keysWithZones == [second.id] && world.account.keys.isEmpty)
        #expect(world.cloud.blobs[second.id] == ["clip 1", "clip 2"])

        // It goes on as soon as the two are connected, and what it has is not lost.
        try await world.settle()
        #expect(phone.key == second && !world.account.all.contains(second.id))
        for member in world.members { #expect(try await member.replica.documents(.clip).count == 3) }

        // And back.
        try await phone.vault.ask(for: .automatic)
        try await world.settle(isHandedOn: false)
        #expect(world.cloud.counts?.mode == .automatic && world.cloud.counts?.key == second.id && world.account.keys.keys.contains(second.id))
    }

    /// The new key counts, its answer was lost, and the app ended. Who may have the key is still known.
    @Test func theGuestsAreStoredBeforeTheKeyCounts() async throws {
        let world = try World(devices: 1)
        try await world.settle()
        let mac = world.members[0]
        let guests = VaultGuests(devices: ["phone": IdentityFingerprint(derivation: 1, hash: Data([1]))])
        try await mac.vault.ask(for: .pairedOnly, guests: guests)
        #expect(try await mac.vault.grant() == nil)
        // The look at the claim is answered, the change of it is not.
        world.cloud.answersBeforeLoss = 1
        await #expect(throws: (any Error).self) { try await mac.check(world.now) }
        let claim = try #require(world.cloud.counts)
        #expect(claim.mode == .pairedOnly)
        mac.restart()
        try await mac.check(world.now)
        #expect(try await mac.vault.grant() == Vault.Grant(key: claim.key, guests: guests))
        try await mac.vault.forgetGrant()
        #expect(try await mac.vault.grant() == nil)
    }

    @Test func oldZonesWaitUntilEverythingIsSaved() async throws {
        let world = try World(devices: 2)
        let (mac, phone) = (world.members[0], world.members[1])
        try await world.copy(phone, 1)
        try await world.settle()
        let first = try #require(mac.key)
        try await mac.vault.ask(for: .pairedOnly)
        try await mac.check(world.now)
        let second = try #require(mac.key)

        // The phone has not looked yet, and saves one more clip with the old key when nobody expects it.
        #expect(phone.mayWrite(world.now))
        nonisolated(unsafe) let (world2, phone2) = (world, phone)
        world.cloud.beforeDelete = { @Sendable in
            try await world2.copy(phone2, 2)
            try await phone2.send(world2.now, limit: 10)
        }
        try await mac.send(world.now, limit: 100)
        _ = try await mac.vault.tidy(now: world.now)
        try await world.expectTheRules("right after the change")

        // Later the phone would have to look first, so it cannot write any more.
        world.now += 2 * Vault.silence
        try await mac.check(world.now)
        try await world.copy(mac, 3)
        _ = try await mac.vault.tidy(now: world.now)
        #expect(world.cloud.keysWithZones == [first.id, second.id], "the old zones went before everything was saved")
        try await world.expectTheRules("two hours later")
        world.cloud.beforeDelete = {}
        try await mac.send(world.now, limit: 100)
        _ = try await mac.vault.tidy(now: world.now)
        #expect(world.cloud.keysWithZones == [second.id])
    }

    /// A record of an old zone that did not come is read again, and the zone stays until it has come.
    @Test func anOldZoneStaysWhileARecordDidNotCome() async throws {
        let world = try World(devices: 2)
        let (mac, phone) = (world.members[0], world.members[1])
        try await world.settle()
        let first = try #require(mac.key)
        try await mac.vault.ask(for: .pairedOnly)
        try await mac.check(world.now)
        let second = try #require(mac.key)
        // The phone has not looked yet, and saves a clip with the old key.
        try await world.copy(phone, 1)
        try await phone.send(world.now, limit: 10)

        world.cloud.losesRecords = true
        world.now += 2 * Vault.silence
        try await mac.check(world.now)
        _ = try await mac.vault.tidy(now: world.now)
        #expect(world.cloud.counts?.old == [first.id] && world.cloud.keysWithZones == [first.id, second.id])

        world.cloud.losesRecords = false
        _ = try await mac.vault.tidy(now: world.now)
        try await mac.send(world.now, limit: 100)
        _ = try await mac.vault.tidy(now: world.now)
        #expect(world.cloud.counts?.old == [] && world.cloud.keysWithZones == [second.id])
        #expect(try await mac.replica.documents(.clip).map(\.0.id) == ["clip 1"])
    }

    @Test func anOldZoneWaitsForARejectedLayout() async throws {
        let world = try World(devices: 1)
        let mac = world.members[0]
        try await mac.check(world.now)
        let first = try #require(mac.key)
        try await mac.vault.ask(for: .pairedOnly)
        try await mac.check(world.now)
        let second = try #require(mac.key)
        let old = try #require(world.cloud.zone(first.id))
        let sealer = Sealer(key: first)
        let cursor = "vault.read.\(first.id)"
        _ = try await mac.vault.tidy(now: world.now)
        let before = try #require(try await mac.replica.state(cursor))

        func save(_ id: String, part: Int) throws {
            let key = DocumentKey(.clip, id)
            let name = sealer.name(of: key)
            let content = Clip.Content(kind: .image, type: "public.png", text: "", blob: .init(size: 201 * 1024, part: part))
            var document = Document()
            document.set(Clip.Field.content, to: content.encoded(), at: Stamp(time: 1, device: 2))
            _ = old.save(name, try SealedDocument.seal(key, document, as: name, with: sealer), base: old.records[name]?.tag)
            world.cloud.putBlob(id, first.id)
        }
        func send(_ id: String) async throws {
            // The check of originals finds the new zone lacks this copy.
            let blob = try #require(try await mac.replica.blob(of: id))
            try await mac.replica.sendAgain([(blob, 0)])
            try await mac.send(world.now, limit: 100)
        }

        try save("good", part: 2048)
        try save("later", part: 1024)
        _ = try await mac.vault.tidy(now: world.now)
        #expect(try await mac.replica.documents(.clip).map(\.0.id) == ["good"])
        #expect(try await mac.replica.state(cursor) == before)

        // Even when every accepted record has been saved, the rejected one is still in the old zone.
        world.now += 2 * Vault.silence
        try await mac.check(world.now)
        try await send("good")
        #expect(try await !mac.vault.tidy(now: world.now))
        #expect(try await mac.replica.state(cursor) == before)
        #expect(world.cloud.counts?.old == [first.id] && world.cloud.keysWithZones == [first.id, second.id])

        try save("later", part: 2048)
        #expect(try await !mac.vault.tidy(now: world.now))
        #expect(try await mac.replica.state(cursor) == Data(String(old.lastTag).utf8))
        try await send("later")
        #expect(try await mac.vault.tidy(now: world.now))
        #expect(world.cloud.zone(second.id)?.records.count == 2)
        #expect(world.cloud.keysWithZones == [second.id] && world.cloud.blobs[second.id] == ["good", "later"])
    }

    @Test func aRecordThatDidNotComeIsCounted() throws {
        let key = VaultKey()
        let sealer = Sealer(key: key)
        let document = DocumentKey(.clip, "a")
        let zone = CloudZones(key.id).documents
        let record = CKRecord(recordType: CloudLink.recordType, recordID: CKRecord.ID(recordName: sealer.name(of: document), zoneID: zone))
        var content = Document()
        content.set(Document.content, to: Data([1]), at: Stamp(time: 1, device: 1))
        record["body"] = try SealedDocument.seal(document, content, as: record.recordID.recordName, with: sealer)
        let lost = CKRecord.ID(recordName: "lost", zoneID: zone)
        let read = try CloudVaultZones.contents([record.recordID: .success(record), lost: .failure(CKError(.networkFailure))], with: sealer)
        #expect(read.documents.map(\.0) == [document] && read.unreadable == 1)
    }

    /// Deleting the zones of an old key failed for one of them. The key stays in the claim until all are gone.
    @Test func anOldKeyStaysUntilAllItsZonesAreGone() async throws {
        let world = try World(devices: 1)
        let mac = world.members[0]
        try await world.copy(mac, 1)
        try await world.settle()
        let first = try #require(mac.key)
        #expect(world.cloud.blobs[first.id] == ["clip 1"])
        try await mac.vault.ask(for: .pairedOnly)
        try await mac.check(world.now)
        let second = try #require(mac.key)

        world.cloud.failingDeletes = 1
        world.now += 2 * Vault.silence
        try await mac.check(world.now)
        try await mac.send(world.now, limit: 100)
        _ = try? await mac.vault.tidy(now: world.now)
        #expect(world.cloud.counts?.old == [first.id] && world.cloud.blobs[first.id] == ["clip 1"])

        _ = try await mac.vault.tidy(now: world.now)
        #expect(world.cloud.counts?.old == [] && world.cloud.keysWithZones == [second.id] && world.cloud.blobs[first.id] == nil)
    }

    @Test func zonesThatWereNeverMadeAreGoneToo() throws {
        let zones = CloudZones(VaultKey().id)
        try CloudVaultZones.checkDeleted([zones.documents, zones.blobs], [zones.documents: .success(()), zones.blobs: .failure(CKError(.zoneNotFound))])
        #expect(throws: CKError.self) { try CloudVaultZones.checkDeleted([zones.documents], [zones.documents: .failure(CKError(.zoneBusy))]) }
        #expect(throws: CKError.self) { try CloudVaultZones.checkDeleted([zones.documents], [:]) }
    }

    /// The old key is still enough for a device that was away to be recognized.
    @Test func keyboardMigrationCanResumeAfterKeyRotation() throws {
        let own = SecretBox()
        let shared = Chain(.init())
        let old = VaultKey()
        let keys = VaultKeyring(shared: shared, own: own)
        try keys.keep(old)
        try keys.leaveBehind(except: [])
        let reopened = VaultKeyring(shared: shared, own: own)
        #expect(try reopened.previousSealer(for: old.id)?.key.id == old.id)
        #expect(try reopened.previousSealer(for: VaultKey().id) == nil)
        #expect(try reopened.key(old.id) == nil)
    }

    @Test func aRetiredKeyIsRememberedForAWhile() async throws {
        let world = try World(devices: 1)
        try await world.settle()
        let mac = world.members[0]
        let first = try #require(mac.key)
        try await mac.vault.ask(for: .pairedOnly)
        try await world.settle()
        let keys = VaultKeyring(shared: mac.chain, own: mac.secrets)
        #expect(try keys.key(first.id) == nil)
        #expect(try keys.formerKeys(now: world.now) == [first])
        #expect(try keys.formerKeys(now: world.now + 91 * 24 * 3600).isEmpty)
    }

    /// The steps of the model in random order, with answers that get lost and apps that end anywhere.
    @Test func allDevicesEndWithOneKeyAndNoClipIsLost() async throws {
        for seed in 0..<150 {
            var dice = Dice(seed)
            let world = try World(devices: 2 + dice.roll(2))
            try await world.settle()
            for step in 1...80 {
                let member = world.members[dice.roll(world.members.count)]
                switch dice.roll(22) {
                case 0...1: try await world.copy(member, step)
                case 2...5: try? await member.check(world.now)
                case 6...8: try await member.send(world.now, limit: 1 + dice.roll(3))
                case 9...10: try await member.fetch()
                case 11: try? await member.vault.ask(for: dice.chance(60) ? .pairedOnly : .automatic)
                case 12: world.cloud.lostAnswers = 1 + dice.roll(2)
                case 13: member.restart()
                case 14...15: try await world.hand(world.members[dice.roll(world.members.count)], member)
                case 16: member.chain.sync()
                case 17...18: _ = try? await member.vault.tidy(now: world.now)
                case 19: world.now += Double(dice.roll(90)) * 60
                default: world.now += 60
                }
                try await world.expectTheRules("seed \(seed), step \(step)")
            }
            world.cloud.lostAnswers = 0
            try await world.settle()

            let claim = try #require(world.cloud.counts)
            #expect(world.members.allSatisfy { $0.key?.id == claim.key }, "seed \(seed): not all devices have the key")
            #expect(claim.old.isEmpty && world.cloud.keysWithZones == [claim.key], "seed \(seed): old zones are left")
            if claim.mode == .pairedOnly { #expect(!world.account.all.contains(claim.key), "seed \(seed): the key was in iCloud Keychain") }
            #expect(world.account.keys.keys.allSatisfy { $0 == claim.key }, "seed \(seed): an old key is in iCloud Keychain")
            for member in world.members {
                let clips = Set(try await member.replica.documents(.clip).map(\.0.id))
                #expect(clips == world.clips, "seed \(seed), device \(member.number): \(world.clips.subtracting(clips)) is missing")
            }
            #expect(world.cloud.blobs[claim.key] ?? [] == world.clips, "seed \(seed): originals are missing")
        }
    }

    // MARK: Somebody else in the account

    private let foreign = VaultKey()
    /// Two devices that follow the same paired key.
    private func pairedWorld() async throws -> (World, Member, Member, old: VaultKey, key: VaultKey) {
        let world = try World(devices: 2)
        try await world.settle()
        let old = try #require(world.members[0].key)
        try await world.members[0].vault.ask(for: .pairedOnly)
        try await world.settle()
        let key = try #require(world.members[1].key)
        #expect(world.cloud.counts?.mode == .pairedOnly && world.members[0].key == key && key != old)
        return (world, world.members[0], world.members[1], old, key)
    }

    /// Somebody put a key of their own into iCloud Keychain and wrote a record. In none of these cases a device
    /// uses another key, or writes.
    @Test func aForgedClaimIsNotFollowed() async throws {
        let (world, mac, phone, old, key) = try await pairedWorld()
        let claim = try #require(world.cloud.counts)
        try world.account.add(foreign)
        func place(_ key: VaultKey, _ mode: VaultMode) -> VaultClaim.Place { .init(key: key.id, mode: mode) }
        let next = claim.number + 1
        // They have the key that was in the keychain, and can prove anything with it.
        let fromOld = VaultClaim(place(old, .automatic), number: claim.number, steps: [], sealedBy: old).followed(by: foreign, .automatic, before: old)
        let stolen = VaultClaim.Step(from: claim.place, to: place(foreign, .automatic), number: next, suite: claim.suite, proof: claim.steps[0].proof)
        let forgeries: [(String, VaultClaim)] = [
            ("their key", VaultClaim(place(foreign, .automatic), number: next, sealedBy: foreign)),
            ("their key in the paired mode", VaultClaim(place(foreign, .pairedOnly), number: next, sealedBy: foreign)),
            ("their key with the real steps", VaultClaim(place(foreign, .automatic), number: next, steps: claim.steps, sealedBy: foreign)),
            ("their key with a proof under the old one", fromOld),
            ("their key with a proof that belongs to another step", VaultClaim(place(foreign, .automatic), number: next, steps: [stolen], sealedBy: foreign)),
            ("the old key", VaultClaim(place(old, .automatic), number: next, steps: claim.steps, sealedBy: old)),
            ("the same key in the easier mode", VaultClaim(place: place(key, .automatic), old: [], number: next, steps: claim.steps, suite: claim.suite, seal: claim.seal)),
            ("more old keys", VaultClaim(place: claim.place, old: [foreign.id], number: next, steps: claim.steps, suite: claim.suite, seal: claim.seal)),
            ("a number that runs over", VaultClaim(place(foreign, .automatic), number: .max, sealedBy: foreign)),
            ("an earlier record", world.cloud.records[0]), ("the record before", world.cloud.records[world.cloud.records.count - 2]),
        ]
        for (name, forgery) in forgeries {
            world.cloud.forge(forgery)
            for member in [mac, phone] {
                member.chain.sync()
                #expect(try await member.vault.check(now: world.now) == .changed, "\(name)")
                try await member.check(world.now)
                #expect(member.key == key && !member.mayWrite(world.now), "\(name)")
                #expect(try await member.vault.known()?.seal == claim.seal, "\(name)")
                _ = try await member.vault.tidy(now: world.now + 2 * Vault.silence)
            }
            // When the right record is back, everything goes on.
            world.cloud.forge(claim)
            #expect(try await mac.vault.check(now: world.now) == .open(key), "\(name)")
        }
        #expect(world.cloud.keysWithZones == [key.id])
    }

    /// The record is gone. A device that has the key writes it again, and one that waits for the key makes no
    /// easier one.
    @Test func aClaimThatWasDeletedIsNotReplacedByAnEasierOne() async throws {
        let world = try World(devices: 2)
        try await world.settle()
        let (mac, phone) = (world.members[0], world.members[1])
        try await mac.vault.ask(for: .pairedOnly)
        try await mac.check(world.now)
        let key = try #require(mac.key)
        #expect(try await phone.vault.check(now: world.now) == .needsPairing(key.id))
        world.cloud.forge(nil)
        #expect(try await phone.vault.check(now: world.now) == .needsPairing(key.id))
        #expect(world.cloud.counts == nil)
        #expect(try await mac.vault.check(now: world.now) == .open(key))
        let claim = try #require(world.cloud.counts)
        #expect(claim.key == key.id && claim.mode == .pairedOnly && claim.isSealed(by: key))
        // The proof from the old key is still there for the phone.
        _ = try await phone.vault.take(VaultOffer(key: key))
        #expect(try await phone.vault.check(now: world.now) == .open(key))
    }

    /// Several changes while a device was away. It follows over the proofs, if it gets the keys for them.
    @Test func aDeviceThatWasAwayFollowsOverSeveralSteps() async throws {
        let world = try World(devices: 2)
        try await world.settle()
        let (mac, phone) = (world.members[0], world.members[1])
        for mode in [VaultMode.pairedOnly, .automatic, .pairedOnly] {
            try await mac.vault.ask(for: mode)
            try await mac.check(world.now)
        }
        let key = try #require(mac.key)
        let claim = try #require(world.cloud.counts)
        #expect(claim.steps.count == 3 && claim.mode == .pairedOnly)
        for _ in 0..<60 {
            world.now += Vault.checkInterval
            try await mac.check(world.now)
            try await mac.send(world.now, limit: 10)
            _ = try await mac.vault.tidy(now: world.now)
        }
        #expect(world.cloud.counts?.old == [] && world.account.keys.isEmpty)
        // The key in the middle is neither in iCloud Keychain nor here.
        phone.chain.forget()
        guard case .needsPairing = try await phone.vault.check(now: world.now) else { return _ = Issue.record("the phone does not say what it needs") }
        // The first step was proven, so the phone knows of the paired mode. A proof under the first key, which was in
        // the keychain, does not lead it anywhere else.
        #expect(try await phone.vault.known()?.mode == .pairedOnly)
        let former = try await mac.vault.formerKeys(now: world.now)
        let first = try #require(former.first { $0.id == world.cloud.records[0].key })
        try world.account.add(foreign)
        phone.chain.sync()
        let forgery = VaultClaim(.init(key: first.id, mode: .automatic), number: 50, sealedBy: first).followed(by: foreign, .automatic, before: first)
        world.cloud.forge(forgery)
        #expect(try await phone.vault.check(now: world.now) == .changed)
        world.cloud.forge(world.cloud.records[world.cloud.records.count - 2])

        _ = try await phone.vault.take(VaultOffer(key: key))
        #expect(try await phone.vault.check(now: world.now) != .open(key), "a key without proofs was used")
        _ = try await phone.vault.take(VaultOffer(key: key, former: mac.vault.formerKeys(now: world.now)))
        #expect(try await phone.vault.check(now: world.now) == .open(key))
    }

    /// Without proofs a device believes another one only if both follow the same paired key, or if the person
    /// has just joined it with a code.
    @Test func aKeyThatIsHandedOverIsBelievedOnlyFromTheRightDevice() async throws {
        for (under, isFromCode, isBelieved) in [("key", false, true), ("old", false, false), ("none", false, false), ("none", true, true)] {
            let (world, mac, _, old, key) = try await pairedWorld()
            let new = VaultKey()
            world.cloud.forge(VaultClaim(.init(key: new.id, mode: .pairedOnly), number: 1, sealedBy: new))
            let connection = under == "key" ? key.id : under == "old" ? old.id : nil
            _ = try await mac.vault.take(VaultOffer(key: new, under: connection, isFromCode: isFromCode))
            #expect(try await mac.vault.check(now: world.now) == (isBelieved ? .open(new) : .changed))
            #expect(try await mac.vault.known()?.key == (isBelieved ? new.id : key.id))
        }
        // In the automatic mode a connection under the old key says nothing: it was in the keychain.
        let world = try World(devices: 1)
        try await world.settle()
        let (mac, new) = (world.members[0], VaultKey())
        let old = try #require(mac.key)
        world.cloud.forge(VaultClaim(.init(key: new.id, mode: .pairedOnly), number: 9, sealedBy: new))
        _ = try await mac.vault.take(VaultOffer(key: new, under: old.id))
        #expect(try await mac.vault.check(now: world.now) == .changed)
    }

    /// The person turns sync on again after `claimChanged`.
    @Test func thePersonDecidesAfterAForgery() async throws {
        let (world, mac, phone, _, key) = try await pairedWorld()
        try world.account.add(foreign)
        let forgery = VaultClaim(.init(key: foreign.id, mode: .automatic), number: 99, sealedBy: foreign)
        world.cloud.forge(forgery)
        for member in world.members { member.chain.sync() }
        #expect(try await mac.vault.check(now: world.now, isAskedFor: true) == .open(key))
        #expect(world.cloud.counts?.key == key.id && world.cloud.counts?.mode == .pairedOnly)
        #expect(try await phone.vault.check(now: world.now) == .open(key))

        // In the automatic mode everything depends on iCloud Keychain, so the record is taken as it is.
        let easy = try World(devices: 1)
        try await easy.settle()
        let other = VaultKey()
        try easy.account.add(other)
        easy.members[0].chain.sync()
        easy.cloud.forge(VaultClaim(.init(key: other.id, mode: .automatic), number: 1, sealedBy: other))
        #expect(try await easy.members[0].vault.check(now: easy.now) == .changed)
        #expect(try await easy.members[0].vault.check(now: easy.now, isAskedFor: true) == .open(other))
    }

    /// The steps of the model in random order, with somebody who writes what they can in between. They have
    /// every key that was ever in iCloud Keychain.
    @Test func nothingIsEverSealedForSomebodyElse() async throws {
        for seed in 0..<150 {
            var dice = Dice(seed + 5_000)
            let world = try World(devices: 2)
            try await world.settle()
            var theirs = [foreign]
            /// The last paired key that each device has followed.
            var paired: [Int: VaultKey.ID] = [:]
            for step in 1...70 {
                let member = world.members[dice.roll(2)]
                switch dice.roll(16) {
                case 0...5: try? await member.check(world.now)
                case 6: try? await member.vault.ask(for: dice.chance(75) ? .pairedOnly : .automatic)
                case 7...8: try await world.hand(world.members[dice.roll(2)], member)
                case 9: member.chain.sync()
                case 10: member.restart()
                case 11: world.now += Double(dice.roll(90)) * 60
                case 12: _ = try? await member.vault.tidy(now: world.now)
                default:
                    theirs = [foreign] + world.account.all.compactMap { id in world.everyKey[id] }
                    let key = theirs[dice.roll(theirs.count)]
                    let mode: VaultMode = dice.chance(50) ? .automatic : .pairedOnly
                    let now = world.cloud.counts
                    switch dice.roll(5) {
                    case 0: world.cloud.forge(nil)
                    case 1: world.cloud.forge(world.cloud.records[dice.roll(world.cloud.records.count)])
                    case 2: if let now { world.cloud.forge(VaultClaim(.init(key: key.id, mode: mode), number: now.number + dice.roll(3), steps: now.steps, sealedBy: key)) }
                    case 3:
                        // A proof under a key that they have, from a claim that was there.
                        let base = world.cloud.records[dice.roll(world.cloud.records.count)]
                        if let before = theirs.first(where: { $0.id == base.key }) { world.cloud.forge(base.followed(by: key, mode, before: before)) }
                    default:
                        if let now {
                            world.cloud.forge(VaultClaim(place: .init(key: now.key, mode: mode), old: [key.id], number: now.number + 1, steps: now.steps, suite: now.suite, seal: now.seal))
                        }
                    }
                    try world.account.add(foreign)
                }
                for member in world.members {
                    if let key = member.key { world.everyKey[key.id] = key }
                    if let claim = try await member.vault.known(), claim.mode == .pairedOnly { paired[member.number] = claim.key }
                    guard member.mayWrite(world.now), let key = member.key, let last = paired[member.number], !world.account.all.contains(last) else { continue }
                    #expect(key != foreign && !world.account.all.contains(key.id), "seed \(seed), step \(step): device \(member.number) seals for somebody else")
                }
            }
        }
    }

    // MARK: Another suite

    private func newer(_ key: VaultKey) -> Sealer {
        Sealer(key: key, profile: .test(SuitePolicy(offered: [.quick]), storage: SuitePolicy(offered: [.storageChaCha], accepted: [.storageAES])))
    }

    /// Records are sealed again in place, in small steps, also while a device has something new. The app can
    /// stop in between.
    @Test func recordsAreSealedAgainWithTheNewSuite() async throws {
        let (key, zone) = (VaultKey(), SimulatedCloud())
        let (old, new) = (Sealer(key: key), newer(key))
        let replica = try Replica(path: ":memory:", device: 1)
        let other = try Replica(path: ":memory:", device: 2)
        func send(_ replica: Replica, _ sealer: Sealer, _ urgency: Replica.Urgency, limit: Int) async throws -> Int {
            let names = try await replica.unsentNames(urgency, limit: limit)
            for name in names {
                let outgoing = try #require(try await replica.outgoing(name))
                let body = try SealedDocument.seal(outgoing.key, outgoing.document, as: name, with: sealer)
                switch zone.save(name, body, base: outgoing.base.flatMap { Int(String(decoding: $0, as: UTF8.self)) }) {
                case .saved(let tag): try await replica.confirm(outgoing, base: Data(String(tag).utf8))
                case .conflict(let record?): try await replica.resolve(outgoing, with: incoming(name, record, sealer))
                case .conflict(nil): Issue.record("a record is gone")
                }
            }
            return names.count
        }
        func incoming(_ name: String, _ record: SimulatedCloud.Record, _ sealer: Sealer) throws -> Replica.Incoming {
            let (key, document) = try SealedDocument.open(record.body, as: name, with: sealer)
            return .init(name: name, key: key, document: document, base: Data(String(record.tag).utf8), isOutdated: sealer.isOutdated(record.body))
        }
        func fetch(_ replica: Replica, _ sealer: Sealer) async throws { try await replica.merge(zone.records.map { try incoming($0.key, $0.value, sealer) }) }

        for replica in [replica, other] { try await replica.adopt(old) }
        try await replica.edit { for number in 0..<30 { try $0.set(DocumentKey(.clip, "\(number)"), 1, to: Data([1])) } }
        _ = try await send(replica, old, .now, limit: 100)
        try await fetch(other, old)

        // A new Deck on this device: nothing to send for the person, and something for a quiet moment.
        try await replica.adopt(new)
        #expect(try await replica.unsentNames(.later).isEmpty)
        #expect(try await replica.unsentNames(.whenever).count == 30)
        #expect(try await send(replica, new, .whenever, limit: 10) == 10)
        // The old Deck reads the new suite too, because it was accepted before anybody wrote with it.
        try await fetch(other, old)
        try await other.edit { try $0.set(DocumentKey(.clip, "0"), 2, to: Data([2])) }
        _ = try await send(other, old, .now, limit: 10)
        // The app starts again in the middle.
        try await replica.adopt(new)
        while try await send(replica, new, .whenever, limit: 7) > 0 {}
        try await fetch(replica, new)
        while try await send(replica, new, .whenever, limit: 7) > 0 {}
        #expect(zone.records.values.allSatisfy { !new.isOutdated($0.body) })
        #expect(try await replica.document(DocumentKey(.clip, "0"))?[2] == Data([2]), "a change was lost")
        #expect(try await replica.documents(.clip).count == 30)
    }

    @Test func hexadecimalDigits() {
        let all = Data(0...255)
        #expect(all.hex == all.map { String(format: "%02x", $0) }.joined())
        #expect(all.dropFirst(3).hex == String(all.hex.dropFirst(6)) && Data().hex.isEmpty)
        #expect(Data(hex: all.hex) == all && Data(hex: all.hex.uppercased()) == all && Data(hex: "") == Data())
        #expect(["0", "0g", "g0", "/0", ":0", "@0", "é"].allSatisfy { Data(hex: $0) == nil })
    }

    @Test func aSuiteThatIsOutOfUseIsNotRead() throws {
        let key = VaultKey()
        let sealed = try Sealer(key: key).seal(Data([1, 2]), as: "a")
        #expect(try newer(key).open(sealed, as: "a") == Data([1, 2]))
        let strict = Sealer(key: key, profile: .test(SuitePolicy(offered: [.quick]), storage: SuitePolicy(offered: [.storageChaCha])))
        #expect(throws: SealError.refusedSuite(.storageAES)) { try strict.open(sealed, as: "a") }
        let older = CryptoProfile(suites: [.quick], connections: SuitePolicy(offered: [.quick]), storage: SuitePolicy(offered: [.quick]))
        #expect(throws: SealError.unknownSuite(.storageAES)) { try Sealer(key: key, profile: older).open(sealed, as: "a") }
        // The header is authenticated.
        var changed = sealed
        changed[2] = UInt8(truncatingIfNeeded: SuiteID.storageChaCha.rawValue)
        #expect(throws: SealError.rejected) { try Sealer(key: key).open(changed, as: "a") }
    }
}
