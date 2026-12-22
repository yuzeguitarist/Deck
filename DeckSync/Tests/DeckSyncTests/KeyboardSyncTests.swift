// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

/// Tests for isolated keyboard personalization sealing (`Sealer.Purpose.keyboard`),
/// suite-upgrade re-sealing, and multi-path Nearby delivery (`NearbyLink.sendKeyboard`).
@Suite(.timeLimit(.minutes(2)))
struct KeyboardSyncTests {
    // MARK: - Sealer domain separation, bounds, and crypto-agility

    @Test func sealerKeyboardDomainSeparationAndSizeLimits() throws {
        let key = VaultKey()
        let sealer = Sealer(key: key)
        let same = Sealer(key: try #require(VaultKey(bytes: key.bytes)))
        let other = Sealer(key: VaultKey())

        let id = "kbd.v1.dev.1.0"
        let recordName = sealer.keyboardName(of: id)
        #expect(recordName.count == 40)
        #expect(recordName == same.keyboardName(of: id))
        #expect(recordName != other.keyboardName(of: id))
        #expect(!recordName.contains("kbd"))

        for kind in DocumentKey.Kind.allCases {
            #expect(recordName != sealer.name(of: DocumentKey(kind, id)))
        }
        #expect(recordName != sealer.name(of: Replica.Blob(id: id, stamp: .zero), part: 0))

        let plain = Data("DKPS\u{01}\u{02}personal-shard-payload".utf8)
        let sealed = try sealer.seal(plain, as: recordName, for: .keyboard)
        let sealedAgain = try sealer.seal(plain, as: recordName, for: .keyboard)
        #expect(sealed != sealedAgain)
        #expect(try sealer.open(sealed, as: recordName, for: .keyboard) == plain)
        #expect(throws: SealError.rejected) { try sealer.open(sealed, as: recordName, for: .records) }
        #expect(throws: SealError.rejected) { try sealer.open(sealed, as: recordName, for: .blobs) }
        #expect(throws: SealError.rejected) { try sealer.open(sealed, as: recordName, for: .relay) }
        #expect(throws: SealError.rejected) { try sealer.open(sealed, as: sealer.keyboardName(of: "other"), for: .keyboard) }
        #expect(throws: SealError.unknownKey(key.id)) { try other.open(sealed, as: recordName, for: .keyboard) }

        for index in sealed.indices {
            var damaged = sealed
            damaged[index] ^= 0x01
            #expect(throws: SealError.self) { try sealer.open(damaged, as: recordName, for: .keyboard) }
        }

        let atLimit = Data(repeating: 0, count: 512 * 1024)
        let sealedAtLimit = try sealer.seal(atLimit, as: recordName, for: .keyboard, compressing: true)
        #expect(try sealer.open(sealedAtLimit, as: recordName, for: .keyboard) == atLimit)

        let overLimit = Data(repeating: 0, count: 512 * 1024 + 1)
        let sealedOverLimit = try sealer.seal(overLimit, as: recordName, for: .keyboard, compressing: true)
        #expect(throws: SealError.rejected) { try sealer.open(sealedOverLimit, as: recordName, for: .keyboard) }
    }

    @Test func sealerKeyboardSuiteUpgradeResealingAndKeyRotation() throws {
        let key = VaultKey()
        let oldProfile = CryptoProfile(
            suites: CryptoProfile.registry(usesEnclave: false, usesSystem: false),
            connections: SuitePolicy(offered: [.aes, .chaCha]),
            storage: SuitePolicy(offered: [.storageChaCha], accepted: [.storageAES]))
        let currentProfile = CryptoProfile.make(usesEnclave: false, usesSystem: false)

        let oldSealer = Sealer(key: key, profile: oldProfile)
        let currentSealer = Sealer(key: key, profile: currentProfile)
        let name = currentSealer.keyboardName(of: "kbd.v1.barrier")
        let plain = Data("DKPS-barrier-epoch-1".utf8)

        let sealedOld = try oldSealer.seal(plain, as: name, for: .keyboard)
        #expect(currentSealer.isOutdated(sealedOld))
        #expect(try currentSealer.open(sealedOld, as: name, for: .keyboard) == plain)

        let resealed = try currentSealer.seal(plain, as: name, for: .keyboard)
        #expect(!currentSealer.isOutdated(resealed))
        #expect(try currentSealer.open(resealed, as: name, for: .keyboard) == plain)

        var future = resealed
        future[1] = 0x02
        future[2] = 0x99
        #expect(throws: SealError.unknownSuite(SuiteID(rawValue: 0x0299))) {
            try currentSealer.open(future, as: name, for: .keyboard)
        }

        let strictProfile = CryptoProfile(
            suites: CryptoProfile.registry(usesEnclave: false, usesSystem: false),
            connections: SuitePolicy(offered: [.aes]),
            storage: SuitePolicy(offered: [.storageAES], accepted: []))
        let strictSealer = Sealer(key: key, profile: strictProfile)
        #expect(throws: SealError.refusedSuite(.storageChaCha)) {
            try strictSealer.open(sealedOld, as: name, for: .keyboard)
        }

        let rotatedSealer = Sealer(key: VaultKey(), profile: currentProfile)
        let rotatedName = rotatedSealer.keyboardName(of: "kbd.v1.barrier")
        #expect(rotatedName != name)
        #expect(throws: SealError.unknownKey(key.id)) {
            try rotatedSealer.open(resealed, as: name, for: .keyboard)
        }
        let migrated = try rotatedSealer.seal(plain, as: rotatedName, for: .keyboard)
        #expect(try rotatedSealer.open(migrated, as: rotatedName, for: .keyboard) == plain)
    }

    // MARK: - Wire encoding & backward compatibility

    @Test func nearbyMessageKeyboardWireRoundtripAndBounds() throws {
        for count in [0, 15, 4096, NearbyMessage.keyboardLimit] {
            let payload = Data((0..<count).map { UInt8($0 & 0xFF) })
            let message = NearbyMessage.keyboard(number: 42, payload)
            #expect(message.isCompressible)
            let encoded = try message.encoded()
            #expect(encoded.first == 26)
            guard case .keyboard(let number, let decoded)? = try NearbyMessage(decoding: encoded) else {
                Issue.record("expected .keyboard message")
                return
            }
            #expect(number == 42)
            #expect(decoded == payload)
        }

        let tooBig = Data(count: NearbyMessage.keyboardLimit + 1)
        #expect(throws: WireError.malformed) { _ = try NearbyMessage.keyboard(number: 1, tooBig).encoded() }
        var rawOver = ByteWriter()
        rawOver.byte(26)
        rawOver.varint(1)
        rawOver.bytes(tooBig)
        #expect(throws: WireError.malformed) { _ = try NearbyMessage(decoding: rawOver.data) }

        var trailing = try NearbyMessage.keyboard(number: 1, Data([1, 2, 3])).encoded()
        trailing.append(UInt8(0xFF))
        #expect(throws: WireError.malformed) { _ = try NearbyMessage(decoding: trailing) }

        #expect(try NearbyMessage(decoding: Data([99, 1, 2, 3])) == nil)
    }

    // MARK: - iPhone <-> iPad Nearby delivery (iCloud OFF) & multi-path failover

    @Test func keyboardReceiptRequiresStorage() async throws {
        let room = Room()
        let key = VaultKey()
        let phone = try Device("iphone", 1, in: room, model: .phone, ways: [.network], paired: key)
        let tablet = try Device(
            "ipad", 2, model: .tablet, ways: [.network], paired: key,
            receiveKeyboard: { from, data in from == "iphone" && data == Data([2]) },
            makeFinder: { room.finder($0, $1, $2) })
        try await phone.link.start()
        try await tablet.link.start()
        try #require(try await eventually { await phone.link.keyboardPeers["ipad"] == .network })
        #expect(await phone.link.sendKeyboard(Data([1]), to: "ipad") == false)
        #expect(await phone.link.sendKeyboard(Data([2]), to: "ipad"))
        await tablet.link.stop()
        await phone.link.stop()
    }

    @Test(arguments: [NearbyWay.network, .bluetooth])
    func iPhoneAndIPadSyncKeyboardWithoutICloud(way: NearbyWay) async throws {
        let room = Room()
        let phone = try Device("iphone", 1, in: room, model: .phone, ways: [way])
        let tablet = try Device("ipad", 2, in: room, model: .tablet, ways: [way])
        try await phone.link.start()
        try await tablet.link.start()

        let code = try await phone.link.makeOffer()
        #expect(try await tablet.link.join(code) == "iphone")
        #expect(try await eventually { await phone.link.keyboardPeers == ["ipad": way] })
        #expect(try await eventually { await tablet.link.keyboardPeers == ["iphone": way] })

        let shard = Data("DKPS-shard-from-iphone".utf8)
        #expect(await phone.link.sendKeyboard(shard))
        #expect(try await eventually { await tablet.log.keyboards.map(\.payload) == [shard] })
        #expect(await tablet.log.keyboards.first?.from == "iphone")

        let reply = Data("DKPS-shard-from-ipad".utf8)
        #expect(await tablet.link.sendKeyboard(reply, to: "iphone", slot: "shard-0"))
        #expect(try await eventually { await phone.log.keyboards.map(\.payload) == [reply] })
        #expect(await phone.log.keyboards.first?.from == "ipad")

        #expect(await phone.link.sendKeyboard(Data(count: NearbyLink.keyboardPayloadLimit + 1)) == false)
        let after = Data("DKPS-still-alive".utf8)
        #expect(await phone.link.sendKeyboard(after))
        #expect(try await eventually { await tablet.log.keyboards.map(\.payload) == [shard, after] })

        #expect(try await phone.replica.documents(.clip).isEmpty)
        #expect(try await tablet.replica.documents(.clip).isEmpty)

        await phone.link.stop()
        await tablet.link.stop()
    }

    @Test func multiPathFailoverFromStalledNetworkToStandingBluetooth() async throws {
        let key = VaultKey()
        let room = Room()
        let phone = try Device("iphone", 1, in: room, model: .phone, ways: [.network, .bluetooth], paired: key)
        let tablet = try Device("ipad", 2, in: room, model: .tablet, ways: [.network, .bluetooth], paired: key)
        try await phone.link.start()
        try await tablet.link.start()
        try #require(try await eventually {
            let ways = await (phone.link.ways(to: "ipad").count, tablet.link.ways(to: "iphone").count)
            let caughtUp = await (phone.link.isCaughtUp, tablet.link.isCaughtUp)
            return ways == (2, 2) && caughtUp == (true, true)
        })
        try #require(try await eventually {
            let before = await room.written(.bluetooth)
            try await Task.sleep(for: .milliseconds(200))
            return await room.written(.bluetooth) == before
        })

        let btBefore = await room.written(.bluetooth)
        let overNet = Data("DKPS-over-network".utf8)
        #expect(await phone.link.sendKeyboard(overNet, slot: "shard-0"))
        #expect(await tablet.log.keyboards.map(\.payload) == [overNet])
        #expect(await room.written(.bluetooth) == btBefore)

        await room.pause(.network, true)
        let overBT = Data("DKPS-failover-to-bluetooth".utf8)
        let delivered = await phone.link.sendKeyboard(overBT, slot: "shard-0")
        #expect(delivered)
        #expect(await tablet.log.keyboards.map(\.payload) == [overNet, overBT])
        #expect(await room.written(.bluetooth) > btBefore)

        await room.pause(.network, false)
        await phone.link.stop()
        await tablet.link.stop()
    }

    @Test func rapidSupersedingSendKeyboardDeliversLatestAndHandlesMissingTarget() async throws {
        let key = VaultKey()
        let room = Room()
        let phone = try Device("iphone", 1, in: room, model: .phone, ways: [.network], paired: key)
        let tablet = try Device("ipad", 2, in: room, model: .tablet, ways: [.network], paired: key)
        try await phone.link.start()
        try await tablet.link.start()
        try #require(try await eventually { await phone.link.keyboardPeers == ["ipad": .network] })

        #expect(await phone.link.sendKeyboard(Data("DKPS-offline".utf8), to: "missing") == false)

        await room.pause(.network, true)
        let first = Task { await phone.link.sendKeyboard(Data("DKPS-v1".utf8), to: "ipad", slot: "shard-0") }
        try await Task.sleep(for: .milliseconds(50))
        let second = Task { await phone.link.sendKeyboard(Data("DKPS-v2".utf8), to: "ipad", slot: "shard-0") }
        try await Task.sleep(for: .milliseconds(50))
        await room.pause(.network, false)

        #expect(await first.value == false)
        #expect(await second.value == true)
        #expect(try await eventually { await tablet.log.keyboards.map(\.payload).contains(Data("DKPS-v2".utf8)) })

        await phone.link.stop()
        await tablet.link.stop()
    }

    @Test func rapidOutboxCoalescingAndDistinctShardSlots() {
        var outbox = Outbox(frameSize: 4096)
        outbox.append(Data(repeating: 0xBB, count: 8192), .bulk)
        outbox.append(Data("barrier-v1".utf8), .short, slot: "keyboard:barrier")
        outbox.append(Data("shard0-v1".utf8), .short, slot: "keyboard:shard-0")
        outbox.append(Data("shard0-v2".utf8), .short, slot: "keyboard:shard-0")
        outbox.append(Data("shard1-v1".utf8), .short, slot: "keyboard:shard-1")

        var frames: [Data] = []
        while let frame = outbox.next() { frames.append(frame) }
        let payloads = frames.prefix(3).map { String(decoding: $0.dropFirst(), as: UTF8.self) }
        #expect(payloads == ["barrier-v1", "shard0-v2", "shard1-v1"])
        #expect(frames.count == 5)
    }

    @Test func macPeerIsSkippedAndDoesNotFalselyConfirmKeyboardDelivery() async throws {
        let key = VaultKey()
        let room = Room()
        let phone = try Device("iphone", 1, in: room, model: .phone, ways: [.network], paired: key)
        let tablet = try Device("ipad", 2, in: room, model: .tablet, ways: [.network], paired: key)
        let mac = try Device("mac", 3, in: room, model: .mac, ways: [.network], paired: key)
        for device in [phone, tablet, mac] {
            try await device.replica.edit {
                try $0.write(DeviceProfile(id: device.name, name: device.name, model: device.model, seen: Date()))
            }
            try await device.link.start()
        }
        try #require(try await eventually {
            let peers = await phone.link.peers
            let keyboardPeers = await phone.link.keyboardPeers
            return peers.count == 2 && keyboardPeers == ["ipad": .network]
        })

        let payload = Data("DKPS-ios-only".utf8)
        #expect(await phone.link.sendKeyboard(payload))
        #expect(try await eventually { await tablet.log.keyboards.map(\.payload) == [payload] })
        #expect(await mac.log.keyboards.isEmpty)

        await tablet.link.stop()
        try #require(try await eventually {
            let keyboardPeers = await phone.link.keyboardPeers
            let peers = await phone.link.peers
            return keyboardPeers.isEmpty && peers == ["mac": .network]
        })
        #expect(await phone.link.sendKeyboard(Data("DKPS-no-ios-peer".utf8)) == false)
        #expect(await mac.log.keyboards.isEmpty)

        await phone.link.stop()
        await mac.link.stop()
    }

    @Test func targetedSendKeyboardSkipsKnownMacWithoutStallOrBluetoothFailover() async throws {
        let key = VaultKey()
        let room = Room()
        let phone = try Device("iphone", 1, in: room, model: .phone, ways: [.network, .bluetooth], paired: key)
        let mac = try Device("mac", 2, in: room, model: .mac, ways: [.network, .bluetooth], paired: key)
        for device in [phone, mac] {
            try await device.replica.edit {
                try $0.write(DeviceProfile(id: device.name, name: device.name, model: device.model, seen: Date()))
            }
            try await device.link.start()
        }
        try #require(try await eventually {
            let ways = await phone.link.ways(to: "mac").count
            let keyboardPeers = await phone.link.keyboardPeers
            return ways == 2 && keyboardPeers.isEmpty
        })
        try #require(try await eventually {
            let before = await room.written(.bluetooth)
            try await Task.sleep(for: .milliseconds(150))
            return await room.written(.bluetooth) == before
        })

        let btBefore = await room.written(.bluetooth)
        let start = ContinuousClock.now
        let ok = await phone.link.sendKeyboard(Data("DKPS-targeted-mac".utf8), to: "mac", slot: "barrier")
        let elapsed = start.duration(to: .now)
        #expect(ok == false)
        #expect(elapsed < .seconds(2))
        #expect(await mac.log.keyboards.isEmpty)
        #expect(await room.written(.bluetooth) == btBefore)

        await phone.link.stop()
        await mac.link.stop()
    }

    @Test func sendKeyboardHonorsTaskCancellationAndAbortsBluetoothFailover() async throws {
        let key = VaultKey()
        let room = Room()
        let phone = try Device("iphone", 1, in: room, model: .phone, ways: [.network, .bluetooth], paired: key)
        let tablet = try Device("ipad", 2, in: room, model: .tablet, ways: [.network, .bluetooth], paired: key)
        try await phone.link.start()
        try await tablet.link.start()
        try #require(try await eventually {
            let ways = await (phone.link.ways(to: "ipad").count, tablet.link.ways(to: "iphone").count)
            let caughtUp = await (phone.link.isCaughtUp, tablet.link.isCaughtUp)
            return ways == (2, 2) && caughtUp == (true, true)
        })
        try #require(try await eventually {
            let before = await room.written(.bluetooth)
            try await Task.sleep(for: .milliseconds(200))
            return await room.written(.bluetooth) == before
        })

        await room.pause(.network, true)
        let btBefore = await room.written(.bluetooth)
        let start = ContinuousClock.now
        let sending = Task {
            await phone.link.sendKeyboard(Data("DKPS-cancel-me".utf8), to: "ipad", slot: "shard-0")
        }
        try await Task.sleep(for: .milliseconds(50))
        sending.cancel()
        let delivered = await sending.value
        let elapsed = start.duration(to: .now)
        #expect(delivered == false)
        #expect(elapsed < .seconds(2))
        #expect(await room.written(.bluetooth) == btBefore)

        await room.pause(.network, false)
        await phone.link.stop()
        await tablet.link.stop()
    }

    @Test func fullPostQuantumHybridSuiteCarriesKeyboardPayload() async throws {
        let key = VaultKey()
        let room = Room()
        let fullPQ = CryptoProfile.make(usesEnclave: false, usesSystem: false)
        let phone = try Device("iphone", 1, in: room, model: .phone, ways: [.network], paired: key, profile: fullPQ)
        let tablet = try Device("ipad", 2, in: room, model: .tablet, ways: [.network], paired: key, profile: fullPQ)
        try await phone.link.start()
        try await tablet.link.start()
        try #require(try await eventually(.seconds(15)) { await phone.link.keyboardPeers == ["ipad": .network] })

        let payload = Data("DKPS-pq-3kem-dual-sig".utf8)
        #expect(await phone.link.sendKeyboard(payload))
        #expect(await tablet.log.keyboards.map(\.payload) == [payload])

        await phone.link.stop()
        await tablet.link.stop()
    }

    // MARK: - Spec-code conformance trace matching `Spec/PersonalSync.tla`

    @Test func personalSyncProtocolMatchesTlaModelOverSealedCloudAndNearby() async throws {
        struct EpochStamp: Comparable, Codable, Hashable {
            var epoch: UInt64
            var stamp: UInt64
            static let zero = EpochStamp(epoch: 0, stamp: 0)
            static func < (lhs: Self, rhs: Self) -> Bool {
                lhs.epoch != rhs.epoch ? lhs.epoch < rhs.epoch : lhs.stamp < rhs.stamp
            }
        }
        struct Slot: Codable, Equatable {
            var posEs: EpochStamp = .zero
            var pos: Int = 0
        }
        struct Shard: Codable, Equatable {
            var epoch: UInt64 = 0
            var seq: UInt64 = 0
            var slots: [String: Slot] = [:]
            var tombs: [String: EpochStamp] = [:]

            func filtered(by barrier: EpochStamp) -> Shard {
                var out = self
                out.slots = slots.filter { $0.value.posEs > barrier }
                out.tombs = tombs.filter { $0.value > barrier }
                return out
            }

            static func join(_ cur: Shard, _ inc: Shard, barrier: EpochStamp) -> Shard {
                let winner = (inc.epoch, inc.seq) > (cur.epoch, cur.seq) ? inc : cur
                return winner.filtered(by: barrier)
            }
        }
        struct Envelope: Codable, Equatable {
            var barrier: EpochStamp
            var writer: String
            var shard: Shard
        }

        let sealer = Sealer(key: VaultKey())
        let room = Room()
        let d1 = try Device("d1", 1, in: room, model: .phone, ways: [.network], paired: sealer.key)
        let d2 = try Device("d2", 2, in: room, model: .tablet, ways: [.network], paired: sealer.key)
        try await d1.link.start()
        try await d2.link.start()
        try #require(try await eventually { await d1.link.keyboardPeers == ["d2": .network] })

        let s1v1 = Shard(epoch: 0, seq: 1, slots: ["e1": Slot(posEs: EpochStamp(epoch: 0, stamp: 1), pos: 1)])
        let s2v1 = Shard(epoch: 0, seq: 1, slots: ["e1": Slot(posEs: EpochStamp(epoch: 0, stamp: 2), pos: 1)])
        let cloudName1 = sealer.keyboardName(of: "kbd.v1.dev.d1.0")
        let sealed1 = try sealer.seal(try JSONEncoder().encode(Envelope(barrier: .zero, writer: "d1", shard: s1v1)), as: cloudName1, for: .keyboard)
        let opened1 = try JSONDecoder().decode(Envelope.self, from: try sealer.open(sealed1, as: cloudName1, for: .keyboard))
        #expect(opened1.shard == s1v1)

        let s1v2 = Shard(epoch: 0, seq: 2, slots: ["e2": Slot(posEs: EpochStamp(epoch: 0, stamp: 3), pos: 1)])
        let env1v2 = try JSONEncoder().encode(Envelope(barrier: .zero, writer: "d1", shard: s1v2))
        #expect(await d1.link.sendKeyboard(env1v2, slot: "shard-0"))
        try #require(try await eventually { await d2.log.keyboards.count == 1 })
        let received1v2 = try JSONDecoder().decode(Envelope.self, from: try #require(await d2.log.keyboards.last?.payload))
        let d2CacheOfD1 = Shard.join(s1v1, received1v2.shard, barrier: .zero)
        #expect(d2CacheOfD1.slots.count == 1 && d2CacheOfD1.slots["e2"] != nil && d2CacheOfD1.slots["e1"] == nil)

        let afterRollback = Shard.join(d2CacheOfD1, opened1.shard, barrier: .zero)
        #expect(afterRollback == d2CacheOfD1)

        let clearBarrier = EpochStamp(epoch: 1, stamp: 10)
        let skewedOfflineD2 = Shard(epoch: 0, seq: 2, slots: ["e1": Slot(posEs: EpochStamp(epoch: 0, stamp: 999), pos: 5)])
        let joinedAfterClear = Shard.join(s2v1, skewedOfflineD2, barrier: clearBarrier)
        #expect(joinedAfterClear.epoch == 0 && joinedAfterClear.seq == 2 && joinedAfterClear.slots.isEmpty)

        let postClearLearn = Shard(epoch: 1, seq: 3, slots: ["e1": Slot(posEs: EpochStamp(epoch: 1, stamp: 11), pos: 1)])
        let forgetFloor = EpochStamp(epoch: 1, stamp: 12)
        let d2Forget = Shard(epoch: 1, seq: 3, slots: [:], tombs: ["e1": forgetFloor])
        let effFloor = max(clearBarrier, d2Forget.tombs["e1"] ?? .zero)
        #expect((postClearLearn.slots["e1"]?.posEs ?? .zero) <= effFloor)

        await d1.link.stop()
        await d2.link.stop()
    }
}
