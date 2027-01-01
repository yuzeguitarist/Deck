// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import Testing
import os

@testable import DeckSync

/// Links over Bluetooth. The radio is a stand-in: a real one would ask for a permission.
@Suite(.timeLimit(.minutes(2)))
struct BluetoothTests {
    private static let timing = BluetoothFinder.Timing(
        search: .milliseconds(60), pause: .milliseconds(60), longestPause: .milliseconds(200), turn: .milliseconds(40), silence: .milliseconds(150),
        answer: .milliseconds(300), hush: .zero, retry: .milliseconds(20), patience: .seconds(3), restingPatience: .seconds(3), avoidance: .seconds(1),
        longestAvoidance: .seconds(2))

    private struct Member {
        let device: Device
        let radio: Ether.Radio
        let memory: Memory
    }

    private actor Memory {
        enum Close { case waiting, released, timedOut }

        private(set) var ids: [UUID] = []
        private(set) var wakes = 0
        private(set) var close: Close?
        func wake() { wakes += 1 }
        func save(_ ids: [UUID]) { self.ids = ids }

        func holdFirstWakeOpen() async {
            guard wakes == 1, close == nil else { return }
            close = .waiting
            let woke = try? await eventually(.seconds(3)) { @Sendable in await self.wakes == 2 }
            close = woke == true ? .released : .timedOut
        }
    }

    private func member(
        _ name: String, _ number: UInt64, _ model: DeviceProfile.Model, _ ether: Ether, _ key: VaultKey?, timing: BluetoothFinder.Timing = timing,
        beforeEnding: @escaping @Sendable (Memory) async -> Void = { _ in }
    ) throws -> Member {
        let radio = ether.radio()
        let memory = Memory()
        let device = try Device(name, number, model: model, ways: [.bluetooth], paired: key) { _, _, link in
            BluetoothFinder(
                radio, isHost: model == .mac, timing: timing, memory: .init(load: { await memory.ids }, save: { await memory.save($0) }),
                wake: { await memory.wake() }
            ) { [weak link] in
                let device = await link?.serve($0, as: $1, met: $2)
                await beforeEnding(memory)
                return device
            } report: { [weak link] in await link?.report($0) }
        }
        return Member(device: device, radio: radio, memory: memory)
    }

    private func introduce(_ members: [Member]) async throws {
        for member in members {
            try await member.device.replica.edit { try $0.write(DeviceProfile(id: member.device.name, name: "", model: member.device.model, seen: Date())) }
        }
    }

    private func areSame(_ a: Member, _ b: Member) async throws -> Bool { try await a.device.everything == b.device.everything }

    /// Starts the link of a Mac, again until the name on its card is larger than that of the other.
    private func start(_ mac: Member, largerThan other: Member) async throws {
        while true {
            let old = mac.radio.cardName
            try await mac.device.link.start()
            try #require(try await eventually { mac.radio.cardName != old })
            if mac.radio.cardName > other.radio.cardName { return }
            await mac.device.link.stop()
        }
    }

    @Test func aPhoneFindsAMacAndComesBackAfterItWasAway() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key), try member("phone", 2, .phone, ether, key))
        try await introduce([mac, phone])
        try await mac.device.copy(["a"])
        #expect(mac.radio.starts + phone.radio.starts == 0)
        try await mac.device.link.start()
        try await phone.device.link.start()
        #expect(try await eventually { try await areSame(mac, phone) })
        #expect(phone.radio.isAdvertising == nil)
        #expect(await phone.device.log.bluetooth == [.searching, .connected])
        // Everybody is here, so nobody looks any more.
        #expect(try await eventually { !phone.radio.isScanning && !mac.radio.isScanning })

        ether.setApart(true)
        #expect(try await eventually { await (mac.device.log.peers, phone.device.log.peers) == ([:], [:]) })
        #expect(try await eventually { await phone.device.log.bluetooth.last == .searching })
        #expect(try await eventually { phone.radio.isScanning })
        try await mac.device.copy(["while the phone was away"])
        try await phone.device.copy(["outside"])
        ether.setApart(false)
        #expect(try await eventually { try await areSame(mac, phone) })

        // The Mac has a new address when the phone comes back.
        ether.setApart(true)
        ether.renew(mac.radio)
        try await mac.device.copy(["under a new address"])
        ether.setApart(false)
        #expect(try await eventually { try await areSame(mac, phone) })
        #expect(phone.radio.links == 1)
        #expect(await phone.memory.ids.first == mac.radio.id)
        await mac.device.link.stop()
        await phone.device.link.stop()
        #expect(try await eventually { await phone.device.log.bluetooth.last == .idle })
    }

    /// iOS has ended the app and starts it again, or the person does. The Mac is known by then.
    @Test func aKnownMacIsConnectedWithoutASearch() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key), try member("phone", 2, .phone, ether, key))
        try await mac.device.link.start()
        try await phone.device.link.start()
        #expect(try await eventually { await phone.memory.ids == [mac.radio.id] })
        await phone.device.link.stop()
        #expect(try await eventually { phone.radio.links == 0 })
        try await phone.device.link.rest()
        #expect(phone.radio.starts == 2)
        #expect(try await eventually { phone.radio.links == 1 })
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    @Test func ofTwoMacsOneOpensTheChannel() async throws {
        for _ in 0..<5 {
            let (ether, key) = (Ether(), VaultKey())
            let macs = [try member("mac 1", 1, .mac, ether, key), try member("mac 2", 2, .mac, ether, key)]
            try await introduce(macs)
            for mac in macs {
                // They know of each other, for example from iCloud.
                for other in macs { try await mac.device.replica.receive(other.device.replica.documents(.device)) }
                try await mac.device.copy(["from \(mac.device.name)"])
                try await mac.device.link.start()
            }
            #expect(try await eventually { try await areSame(macs[0], macs[1]) })
            #expect(macs[0].radio.opened + macs[1].radio.opened == 1)
            #expect(try await eventually { !macs[0].radio.isScanning && !macs[1].radio.isScanning })
            for mac in macs { await mac.device.link.stop() }
        }
    }

    /// The Mac with the larger name waits for the other to open the channel. The other starts again under a name
    /// that is larger still and waits too, until the first reads its card again.
    @Test func aMacThatStartsAgainUnderALargerNameIsCalled() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let macs = [try member("mac 1", 1, .mac, ether, key), try member("mac 2", 2, .mac, ether, key)]
        try await introduce(macs)
        // Only the first knows the other, so only it looks.
        try await macs[0].device.replica.receive(macs[1].device.replica.documents(.device))
        ether.setApart(true)
        try await macs[1].device.link.start()
        #expect(try await eventually { macs[1].radio.isAdvertising != nil })
        try await start(macs[0], largerThan: macs[1])
        ether.setApart(false)
        #expect(try await eventually { macs[0].radio.cards > 0 && macs[0].radio.links == 0 })

        ether.setApart(true)
        await macs[1].device.link.stop()
        try await macs[1].device.replica.receive(macs[0].device.replica.documents(.device))
        try await start(macs[1], largerThan: macs[0])
        ether.setApart(false)
        try await macs[0].device.copy(["a"])
        #expect(try await eventually { try await macs[1].device.texts == ["a"] })
        for mac in macs { await mac.device.link.stop() }
    }

    /// Two new Macs that joined with a code know nothing of each other yet but that they met, and find each
    /// other all the same.
    @Test func twoMacsThatJoinedWithACodeFindEachOther() async throws {
        let ether = Ether()
        let macs = [try member("mac 1", 1, .mac, ether, nil), try member("mac 2", 2, .mac, ether, nil)]
        try await introduce(macs)
        for mac in macs { try await mac.device.link.start() }
        #expect(try await macs[1].device.link.join(macs[0].device.link.makeOffer()) == "mac 1")
        try await macs[0].device.copy(["a"])
        #expect(try await eventually { try await macs[1].device.texts == ["a"] })
        for mac in macs { await mac.device.link.stop() }
    }

    /// A Mac that met another stops looking for it once its profile is deleted, as when it leaves, and also once
    /// the record of the delete is gone.
    @Test func aMacDoesNotLookForAMacWhoseProfileWasDeleted() async throws {
        let ether = Ether()
        let macs = [try member("mac 1", 1, .mac, ether, nil), try member("mac 2", 2, .mac, ether, nil)]
        try await introduce(macs)
        for mac in macs { try await mac.device.link.start() }
        #expect(try await macs[1].device.link.join(macs[0].device.link.makeOffer()) == "mac 1")
        let profile = DocumentKey(.device, "mac 2")
        try await macs[1].device.replica.edit { try $0.delete(profile) }
        await macs[1].device.link.push()
        #expect(try await eventually { try await macs[0].device.replica.document(profile)?.isAlive == false })
        await macs[1].device.link.stop()
        #expect(try await eventually { await macs[0].device.log.peers.isEmpty })
        var scans = macs[0].radio.scans
        try await Task.sleep(for: .milliseconds(500))
        #expect(macs[0].radio.scans == scans && !macs[0].radio.isScanning)

        try await bury(profile, in: macs[0].device.replica)
        scans = macs[0].radio.scans
        await macs[0].device.link.reconnect()
        try await Task.sleep(for: .milliseconds(500))
        #expect(macs[0].radio.scans == scans && !macs[0].radio.isScanning)
        await macs[0].device.link.stop()
    }

    /// A Mac whose profile was deleted joins again with a code. The other has only the deleted profile until the two
    /// are connected, and looks for it all the same: the one that joins has the larger name and waits for the other
    /// to open the channel. Also when the record of the delete is gone.
    @Test(arguments: [false, true]) func aMacLooksForAMacThatJoinsAgainAfterItsProfileWasDeleted(isBuried: Bool) async throws {
        let ether = Ether()
        let macs = [try member("mac 1", 1, .mac, ether, nil), try member("mac 2", 2, .mac, ether, nil)]
        try await introduce(macs)
        for mac in macs { try await mac.device.link.start() }
        #expect(try await macs[1].device.link.join(macs[0].device.link.makeOffer()) == "mac 1")
        let profile = DocumentKey(.device, "mac 2")
        try await macs[1].device.replica.edit { try $0.delete(profile) }
        await macs[1].device.link.push()
        #expect(try await eventually { try await macs[0].device.replica.document(profile)?.isAlive == false })
        await macs[1].device.link.stop()
        #expect(try await eventually { await macs[0].device.log.peers.isEmpty })
        if isBuried { try await bury(profile, in: macs[0].device.replica) }

        // The first forgets where it saw the other, so that only its search can find it. The other looks for the code
        // before they are in reach.
        ether.setApart(true)
        let name = macs[0].radio.cardName
        await macs[0].device.link.reconnect()
        #expect(try await eventually { macs[0].radio.cardName != name })
        try await start(macs[1], largerThan: macs[0])
        let code = try await macs[0].device.link.makeOffer()
        async let host = macs[1].device.link.join(code)
        #expect(try await eventually { macs[1].radio.scannedIDs.contains(BluetoothIDs(key: code.secret, day: NearbyName.day(Date()))) })
        ether.setApart(false)
        #expect(try await host == "mac 1")
        try await macs[0].device.copy(["a"])
        #expect(try await eventually { try await macs[1].device.texts == ["a"] })
        for mac in macs { await mac.device.link.stop() }
    }

    /// Takes the record of a deleted document away, as iCloud does after a while.
    private func bury(_ key: DocumentKey, in replica: Replica) async throws {
        let sealer = Sealer(key: VaultKey())
        try await replica.adopt(sealer)
        for name in try await replica.unsentNames() { try await replica.confirm(try #require(try await replica.outgoing(name)), base: Data([1])) }
        try await replica.gone([sealer.name(of: key)])
        #expect(try await replica.goneIDs(key.kind) == [key.id])
    }

    @Test func aMacLooksForOthersWithPausesAndOnlyIfThereAreSome() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let mac = try member("mac", 1, .mac, ether, key)
        try await mac.device.link.start()
        try await Task.sleep(for: .milliseconds(150))
        #expect(mac.radio.scans == 0)
        #expect(try await eventually { mac.radio.isAdvertising == BluetoothIDs(key: key, day: NearbyName.day(Date())) })
        await mac.device.link.stop()

        try await mac.device.replica.edit { try $0.write(DeviceProfile(id: "other", name: "", model: .mac, seen: Date())) }
        try await mac.device.link.start()
        var wasScanning: [Bool] = []
        for _ in 0..<80 {
            wasScanning.append(mac.radio.isScanning)
            try await Task.sleep(for: .milliseconds(10))
        }
        let share = Double(wasScanning.count { $0 }) / Double(wasScanning.count)
        #expect(share > 0.1 && share < 0.7, "it listens for \(share) of the time")
        await mac.device.link.stop()
    }

    /// A phone in the background has no channel open. It is woken by the doorbell, takes what there is and
    /// closes the channel again.
    @Test(arguments: [false, true]) func theDoorbellWakesAPhoneThatRests(checkAgain: Bool) async throws {
        let (ether, key) = (Ether(), VaultKey())
        var timing = Self.timing
        timing.silence = .seconds(1)
        let mac = try member("mac", 1, .mac, ether, key, timing: timing)
        let phone = try member("phone", 2, .phone, ether, key)
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        #expect(try await eventually { try await areSame(mac, phone) })
        try await mac.device.copy(["while it is awake"])
        #expect(try await eventually { try await areSame(mac, phone) })

        try await phone.device.link.rest()
        // The phone can finish closing before the Mac receives its final read.
        try #require(try await eventually { await mac.device.log.peers.isEmpty })
        #expect(phone.radio.links == 1)
        // It has said that it has everything, so nobody rings for what it got while it was awake.
        try await Task.sleep(for: .seconds(1))
        #expect(await mac.device.log.peers.isEmpty)
        let (opened, rings, wakes) = (phone.radio.opened, mac.radio.rings, await phone.memory.wakes)
        for index in 0..<5 { try await mac.device.copy(["in the night \(index)"]) }
        if checkAgain {
            // One that is on its way answers a check, and one that is here already may be asleep.
            await mac.device.link.wakeOthers()
            try #require(try await eventually { await mac.device.log.peers == ["phone": .bluetooth] })
            await mac.device.link.wakeOthers()
        }
        #expect(try await eventually { try await areSame(mac, phone) })
        #expect(phone.radio.opened == opened + 1)
        #expect(try await eventually { await mac.device.log.peers.isEmpty })
        // All five copies arrived. Only a separate, manual wake should still ring.
        #expect(mac.radio.rings == rings + (checkAgain ? 2 : 1))
        #expect(await phone.memory.wakes == wakes + (checkAgain ? 2 : 1))
        try await mac.device.copy(["once more"])
        #expect(try await eventually { try await areSame(mac, phone) })
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    @Test(arguments: [false, true]) func copiesSurviveEitherRadioBeingOff(phoneOff: Bool) async throws {
        let (ether, key) = (Ether(), VaultKey())
        let mac = try member("mac", 1, .mac, ether, key)
        let phone = try member("phone", 2, .phone, ether, key)
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        try #require(try await eventually { try await areSame(mac, phone) })
        try await phone.device.link.rest()
        let radio = phoneOff ? phone.radio : mac.radio
        ether.setPower(radio, .off)
        try #require(try await eventually { phone.radio.links == 0 })
        try await mac.device.copy(["one"])
        try await phone.device.copy(["two"])
        #expect(try await !phone.device.texts.contains("one"))
        #expect(try await !mac.device.texts.contains("two"))
        ether.setPower(radio, .on)
        #expect(try await eventually { try await areSame(mac, phone) })
        #expect(try await mac.device.texts.count == 2)
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    @Test(arguments: [nil, DeviceProfile.Model.phone, .mac]) func aNewCopyAfterAnAnsweredWakeDoesNotWaitForTheOldBell(
        duringClose: DeviceProfile.Model?
    ) async throws {
        let (ether, key) = (Ether(), VaultKey())
        let phone = try member("phone", 2, .phone, ether, key, timing: .init(hush: .zero)) { memory in
            // The link has seen the channel close, but one finder has yet to hear about it.
            if duringClose == .phone { await memory.holdFirstWakeOpen() }
        }
        let mac = try member("mac", 1, .mac, ether, key, timing: .init(hush: .zero)) { _ in
            if duringClose == .mac { await phone.memory.holdFirstWakeOpen() }
        }
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        try #require(try await eventually { try await areSame(mac, phone) })
        try await phone.device.link.rest()
        try await mac.device.copy(["one"])
        try #require(try await eventually { try await phone.device.texts.contains("one") })
        try #require(try await eventually(.seconds(6)) { await mac.device.log.peers.isEmpty })
        if duringClose != nil {
            try #require(try await eventually(.seconds(2)) { await phone.memory.close == .waiting })
        }
        try await mac.device.copy(["two"])
        #expect(try await eventually(.seconds(2)) { try await phone.device.texts.contains("two") })
        if duringClose != nil {
            #expect(try await eventually(.seconds(1)) { await phone.memory.close == .released })
        }
        #expect(mac.radio.rings == 2)
        #expect(await phone.memory.wakes == 2)
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    @Test func aBellReachesTheAppEvenOnAnOpenChannel() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let mac = try member("mac", 1, .mac, ether, key)
        let phone = try member("phone", 2, .phone, ether, key)
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        try #require(try await eventually { try await areSame(mac, phone) })
        let opened = phone.radio.opened
        // Opening the panel must work even before the Mac hears that the phone is resting.
        await mac.device.link.wakeOthers()
        try #require(try await eventually(.seconds(1)) { await phone.memory.wakes == 1 })
        let resting = Task { try await phone.device.link.rest() }
        try await Task.sleep(for: .milliseconds(350))
        for count in 2...3 {
            await mac.device.link.wakeOthers()
            try #require(try await eventually(.seconds(1)) { mac.radio.rings == count })
            #expect(try await eventually(.seconds(1)) { await phone.memory.wakes == count })
        }
        #expect(phone.radio.opened == opened)
        try await resting.value
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    @Test func readingTheCardDoesNotProveTheDoorbellWorks() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let mac = try member("mac", 1, .mac, ether, key)
        let phone = try member("phone", 2, .phone, ether, key)
        phone.radio.failedSubscriptions = 1
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        try #require(try await eventually { try await areSame(mac, phone) })
        #expect(try await eventually(.seconds(1)) { phone.radio.subscriptions == 2 })
        try await phone.device.link.rest()
        try await mac.device.copy(["asleep"])
        #expect(try await eventually(.seconds(2)) { try await phone.device.texts.contains("asleep") })
        #expect(mac.radio.rings == 1)
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    @Test func aBrokenDoorbellKeepsTheChannelAndRetriesAreBounded() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let mac = try member("mac", 1, .mac, ether, key)
        let phone = try member("phone", 2, .phone, ether, key)
        phone.radio.failedSubscriptions = .max
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        try #require(try await eventually { try await areSame(mac, phone) })
        try #require(try await eventually(.seconds(2)) { phone.radio.subscriptions == 3 })
        // Once the last retry has run, the count must stay put.
        try await Task.sleep(for: .milliseconds(500))
        #expect(phone.radio.subscriptions == 3)
        #expect(await phone.device.log.bluetooth.last == .searching)
        try await mac.device.copy(["awake"])
        #expect(try await eventually { try await phone.device.texts.contains("awake") })
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    /// The Mac of a person is connected to their iPhone already, for the system, and ignores a second connection.
    /// The iPhone uses the first, under the id that the system has for the Mac, and stops asking for the other.
    @Test func aPhoneUsesTheConnectionOfTheSystem() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key), try member("phone", 2, .phone, ether, key))
        try await introduce([mac, phone])
        let link = ether.link(phone.radio, to: mac.radio)
        try await mac.device.copy(["a"])
        try await mac.device.link.start()
        try await phone.device.link.start()
        #expect(try await eventually { try await areSame(mac, phone) })
        #expect(await phone.memory.ids.first == link)
        #expect(try await eventually { phone.radio.waiting.isEmpty && !phone.radio.isScanning })
        #expect(phone.radio.attempts(mac.radio.id) <= 1)

        // The doorbell rings over it too.
        try await phone.device.link.rest()
        #expect(try await eventually { await mac.device.log.peers.isEmpty })
        try await mac.device.copy(["in the night"])
        #expect(try await eventually { try await areSame(mac, phone) })
        #expect(phone.radio.waiting.isEmpty)

        // The system ends its connection. Now the Mac answers the iPhone.
        try await phone.device.link.start()
        ether.unlink(phone.radio, from: mac.radio)
        try await mac.device.copy(["after it"])
        #expect(try await eventually { try await areSame(mac, phone) })
        #expect(try await eventually { phone.radio.waiting.isEmpty })
        #expect(await phone.memory.ids.first == mac.radio.id)
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    /// Another Mac is away, so the iPhone goes on looking and finds the first again under the id that never
    /// connects. It gives that one up, and tries it less and less often.
    @Test func aPhoneGivesUpADeviceThatDoesNotConnect() async throws {
        var timing = Self.timing
        (timing.patience, timing.restingPatience) = (.milliseconds(80), .milliseconds(80))
        (timing.avoidance, timing.longestAvoidance) = (.milliseconds(150), .milliseconds(300))
        let (ether, key) = (Ether(), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key), try member("phone", 2, .phone, ether, key, timing: timing))
        try await introduce([mac, phone])
        try await phone.device.replica.edit { try $0.write(DeviceProfile(id: "mac at work", name: "", model: .mac, seen: Date())) }
        ether.link(phone.radio, to: mac.radio)
        try await mac.device.copy(["a"])
        try await mac.device.link.start()
        try await phone.device.link.start()
        #expect(try await eventually { try await areSame(mac, phone) })
        try await Task.sleep(for: .milliseconds(1500))
        #expect(phone.radio.isScanning && phone.radio.links == 1)
        let attempts = phone.radio.attempts(mac.radio.id)
        #expect(attempts >= 2 && attempts <= 8, "it asked \(attempts) times")
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    /// The system says that a device offers Deck, and the device does not. It is not asked again at once.
    @Test func aLinkedDeviceWithoutDeckIsLeftAlone() async throws {
        let (key, other) = (VaultKey(), UUID())
        let radio = Script()
        let finder = BluetoothFinder(radio, isHost: false, timing: .init()) { _, _, _ in nil } report: { _ in }
        func asks() -> Int { radio.calls.count { if case .connect(other, _) = $0 { true } else { false } } }
        await finder.follow(FinderPlan(keys: [key], sought: nil))
        radio.send(.power(.on))
        radio.send(.linked(other))
        #expect(try await eventually { asks() == 1 })
        radio.send(.hasNothing(other))
        radio.send(.linked(other))
        #expect(try await eventually { radio.calls.contains(.disconnect(other)) })
        try await radio.waitForEarlierEvents()
        #expect(asks() == 1)

        // Somebody advertises Deck: it may run on that device now. It is asked once more, and once only.
        let advertiser = UUID()
        for _ in 0..<2 {
            radio.send(.found(advertiser))
            radio.send(.linked(other))
            #expect(try await eventually { asks() == 2 })
            radio.send(.hasNothing(other))
            #expect(try await eventually { radio.calls.count { $0 == .disconnect(other) } >= 2 })
        }
        try await radio.waitForEarlierEvents()
        #expect(asks() == 2)
        await finder.follow(FinderPlan())
    }

    /// A device of the system without Deck is asked again early, because somebody advertises Deck. This time it
    /// does not answer at all. It is given up like any other, and not waited for without end.
    @Test func aDeviceAskedAgainEarlyIsStillGivenUp() async throws {
        var timing = Self.timing
        (timing.patience, timing.restingPatience) = (.milliseconds(80), .milliseconds(80))
        (timing.avoidance, timing.longestAvoidance) = (.seconds(60), .seconds(60))
        let (key, other) = (VaultKey(), UUID())
        let radio = Script()
        let finder = BluetoothFinder(radio, isHost: false, timing: timing) { _, _, _ in nil } report: { _ in }
        func gaveUp() -> Int { radio.calls.count { $0 == .disconnect(other) } }
        await finder.follow(FinderPlan(keys: [key], sought: nil))
        radio.send(.power(.on))
        radio.send(.linked(other))
        radio.send(.hasNothing(other))
        #expect(try await eventually { gaveUp() == 1 })
        radio.send(.found(UUID()))
        radio.send(.linked(other))
        #expect(try await eventually { gaveUp() == 2 })
        await finder.follow(FinderPlan())
    }

    /// The radio says at once that it cannot connect to a device in reach. The device is left alone for a while,
    /// like one that stays silent, and not asked again and again.
    @Test func aDeviceThatTheRadioCannotConnectToIsLeftAlone() async throws {
        let (key, other) = (VaultKey(), UUID())
        let radio = Script()
        let finder = BluetoothFinder(radio, isHost: false, timing: .init()) { _, _, _ in nil } report: { _ in }
        func asks() -> Int { radio.calls.count { if case .connect(other, _) = $0 { true } else { false } } }
        await finder.follow(FinderPlan(keys: [key], sought: nil))
        radio.send(.power(.on))
        radio.send(.found(other))
        #expect(try await eventually { asks() == 1 })
        radio.send(.disconnected(other))
        #expect(try await eventually { radio.calls.contains(.disconnect(other)) })
        radio.send(.found(other))
        try await radio.waitForEarlierEvents()
        #expect(asks() == 1)
        await finder.follow(FinderPlan())
    }

    /// Deck on the Mac quits and starts again, and the system stays connected to the Mac all the while. That system takes
    /// a moment to hear that Deck is there again, and the phone asks it only once.
    @Test func aPhoneComesBackWhenDeckOnTheMacStartsAgain() async throws {
        var timing = Self.timing
        (timing.avoidance, timing.longestAvoidance, timing.hush) = (.seconds(60), .seconds(60), .milliseconds(600))
        let (ether, key) = (Ether(lag: .milliseconds(300)), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key, timing: timing), try member("phone", 2, .phone, ether, key, timing: timing))
        try await introduce([mac, phone])
        ether.link(phone.radio, to: mac.radio)
        try await mac.device.link.start()
        try await phone.device.link.start()
        #expect(try await eventually { await phone.device.log.peers.count == 1 })
        await mac.device.link.stop()
        #expect(try await eventually { phone.radio.links == 0 && phone.radio.isScanning })
        try await mac.device.copy(["while Deck did not run"])
        try await mac.device.link.start()
        #expect(try await eventually { try await areSame(mac, phone) })
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    @Test func aDeviceListensForNoMoreIDsThanTheSystemTakes() async throws {
        let (ether, paired, cloud, former) = (Ether(), VaultKey(), VaultKey(), VaultKey())
        let phone = try member("phone", 1, .phone, ether, paired)
        await phone.device.link.setVault(NearbyVault(current: cloud, former: [former]))
        try await phone.device.link.start()
        #expect(try await eventually { phone.radio.isScanning })
        let (ids, today) = (phone.radio.scannedIDs, NearbyName.day(Date()))
        #expect(ids.count == BluetoothFinder.scanLimit)
        for key in [paired, cloud, former] {
            for day in -1...1 { #expect(ids.contains(BluetoothIDs(key: key, day: today + day))) }
        }
        await phone.device.link.stop()
    }

    /// The system stops the app of a phone before it has closed its channel. When the bell wakes the app, it closes that
    /// one, and cannot open another at the same moment. Copies in both directions arrive all the same.
    @Test func aBellThatOnlyEndsAnOldChannelIsRungAgain() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key), try member("phone", 2, .phone, ether, key))
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        try #require(try await eventually { try await areSame(mac, phone) })
        let resting = Task { try await phone.device.link.rest() }
        try #require(try await eventually { await phone.device.link.isResting })
        phone.radio.sleep()
        // Its app would close the channel now, and the Mac still waits for that.
        try #require(try await eventually(.seconds(5)) { phone.radio.wantsToClose })
        #expect(await mac.device.log.peers == ["phone": .bluetooth])

        try await phone.device.copy(["kept on the phone"])
        try await mac.device.copy(["copied on the Mac"])
        #expect(try await eventually(.seconds(3)) { try await areSame(mac, phone) })
        #expect(try await mac.device.texts == ["kept on the phone", "copied on the Mac"])
        #expect(mac.radio.rings == 2)
        try await resting.value
        // The visit ends as usual, and nobody rings for that.
        try #require(try await eventually(.seconds(6)) { await mac.device.log.peers.isEmpty })
        try await Task.sleep(for: .milliseconds(600))
        #expect(mac.radio.rings == 2)
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    /// It came, and the system stopped it again before it had everything.
    @Test func aPhoneThatLeavesWithoutEverythingIsRungAgain() async throws {
        let (ether, key) = (Ether(speed: 100_000), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key), try member("phone", 2, .phone, ether, key))
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        try #require(try await eventually { try await areSame(mac, phone) })
        try await phone.device.link.rest()
        try #require(try await eventually { await mac.device.log.peers.isEmpty })
        try await mac.device.copy((0..<12).map { index in "\(index)" + (0..<10_000).map { _ in String(UInt8.random(in: 0...9)) }.joined() })
        try #require(try await eventually { try await phone.device.texts.count > 1 })
        phone.radio.sleep()
        #expect(try await phone.device.texts.count < 12)
        #expect(try await eventually(.seconds(12)) { try await areSame(mac, phone) })
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    /// The newest clips of a long list go first. A phone that rests before the older ones came does not count as one that
    /// has everything.
    @Test func aPhoneThatRestsDuringItsFirstCatchUpGetsTheRestLater() async throws {
        let (ether, key) = (Ether(speed: 60_000), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key), try member("phone", 2, .phone, ether, key))
        try await mac.device.copy((0..<400).map { index in "\(index) " + (0..<400).map { _ in String(UInt8.random(in: 0...9)) }.joined() })
        try await mac.device.link.start()
        try await phone.device.link.start()
        try #require(try await eventually { try await !phone.device.texts.isEmpty })
        let resting = Task { try await phone.device.link.rest() }
        try #require(try await eventually { await phone.device.link.isResting })
        try await Task.sleep(for: .milliseconds(200))
        phone.radio.sleep()
        #expect(try await phone.device.texts.count < 400)
        #expect(try await eventually(.seconds(20)) { try await phone.device.texts.count == 400 })
        try await resting.value
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    /// An original that is too large for Bluetooth, and one that the phone no longer has, are not worth a bell for ever.
    @Test func nobodyRingsForEverForAnOriginal() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key), try member("phone", 2, .phone, ether, key))
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        try #require(try await eventually { try await areSame(mac, phone) })
        for (id, size) in [("large", 9_000_000), ("gone", 10)] {
            try await phone.device.replica.edit { editor in
                try editor.write(Clip(id: id, content: .init(kind: .file, type: "public.data", text: "", blob: .init(size: size), device: "phone"), used: Date()), copied: true)
            }
        }
        await phone.device.link.push()
        try #require(try await eventually { try await areSame(mac, phone) })
        try await phone.device.link.rest()
        try #require(try await eventually(.seconds(8)) { await mac.device.log.peers.isEmpty })
        let rings = mac.radio.rings
        #expect(try await mac.device.link.blob("large", fromCloud: { nil }) == nil)
        #expect(mac.radio.rings == rings)
        // iCloud not answering is one more reason to wake the phone.
        await #expect(throws: ChannelError.self) { try await mac.device.link.blob("gone", fromCloud: { throw ChannelError.stuck }) }
        #expect(mac.radio.rings == rings + 1)
        for _ in 0..<30 {
            _ = try await mac.device.link.blob("gone", fromCloud: { nil })
            try await Task.sleep(for: .milliseconds(160))
        }
        let most = mac.radio.rings
        #expect(most < rings + 15)
        _ = try await mac.device.link.blob("gone", fromCloud: { nil })
        try await Task.sleep(for: .milliseconds(400))
        #expect(mac.radio.rings == most)
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    /// A phone that did not come for a while is rung ever more rarely. A new copy does not wait for that.
    @Test func aNewCopyDoesNotWaitForARareRing() async throws {
        var timing = Self.timing
        timing.repeats = 5
        let (ether, key) = (Ether(), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key, timing: timing), try member("phone", 2, .phone, ether, key))
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        try #require(try await eventually { try await areSame(mac, phone) })
        try await phone.device.link.rest()
        try #require(try await eventually { await mac.device.log.peers.isEmpty })
        phone.radio.isDeaf = true
        let rings = mac.radio.rings
        try await mac.device.copy(["one"])
        // After 0, 0.3, 0.9 and 2.1 s. The next one would come after 4.5 s.
        try #require(try await eventually(.seconds(4)) { mac.radio.rings == rings + 4 })
        phone.radio.isDeaf = false
        try await mac.device.copy(["two"])
        #expect(try await eventually(.seconds(1)) { try await areSame(mac, phone) })
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    /// The phone cannot take one document, and so never has everything. That does not cost more and more bells.
    @Test func aPhoneThatNeverHasEverythingIsLeftAlone() async throws {
        var timing = Self.timing
        timing.repeats = 2
        let (ether, key) = (Ether(), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key, timing: timing), try member("phone", 2, .phone, ether, key))
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        try #require(try await eventually { try await areSame(mac, phone) })
        try await phone.device.link.rest()
        try #require(try await eventually { await mac.device.log.peers.isEmpty })
        try await mac.device.copy(["from the future"], at: Date(timeIntervalSinceNow: 3 * 24 * 3600))
        try #require(try await eventually(.seconds(20)) { mac.radio.rings >= 3 })
        try await Task.sleep(for: .seconds(6))
        let rings = mac.radio.rings
        try await mac.device.copy(["one more"])
        try await Task.sleep(for: .seconds(6))
        #expect(mac.radio.rings == rings + 1)
        // Two within the silence: the second waits for its end, but is not forgotten.
        phone.radio.isDeaf = true
        try await mac.device.copy(["two more"])
        try await Task.sleep(for: .milliseconds(50))
        try await mac.device.copy(["three more"])
        try await Task.sleep(for: .seconds(6))
        #expect(mac.radio.rings == rings + 3)
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    /// The phone closes a channel that was quiet for a while as soon as its app is left, and says nothing more.
    @Test func aPhoneWithEverythingIsNotRungWhenItsAppIsLeft() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key), try member("phone", 2, .phone, ether, key))
        try await introduce([mac, phone])
        try await mac.device.copy(["known"])
        try await mac.device.link.start()
        try await phone.device.link.start()
        try #require(try await eventually { try await areSame(mac, phone) })
        try await phone.device.link.rest()
        try #require(try await eventually { await mac.device.log.peers.isEmpty })
        try await phone.device.link.start()
        try #require(try await eventually { await mac.device.log.peers.count == 1 })
        try await Task.sleep(for: .seconds(4))
        let rings = mac.radio.rings
        try await phone.device.link.rest()
        try #require(try await eventually { await mac.device.log.peers.isEmpty })
        try await Task.sleep(for: .seconds(1))
        #expect(mac.radio.rings == rings)
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    /// Nobody seems to be connected who is not, and the first bell brings the phone.
    @Test func aMacLetsGoOfAPhoneThatSleepsWithAnOpenChannel() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key), try member("phone", 2, .phone, ether, key))
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        try #require(try await eventually { try await areSame(mac, phone) })
        let resting = Task { try await phone.device.link.rest() }
        try #require(try await eventually { await phone.device.link.isResting })
        phone.radio.sleep()
        #expect(try await eventually(.seconds(8)) { await mac.device.log.peers.isEmpty })
        try await mac.device.copy(["in the night"])
        #expect(try await eventually(.seconds(2)) { try await areSame(mac, phone) })
        #expect(mac.radio.rings == 1)
        try await resting.value
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    /// The system stops an app also before it could say that it goes to the background.
    @Test func aPhoneThatSaidNothingBeforeItSleptIsWoken() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key), try member("phone", 2, .phone, ether, key))
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        try #require(try await eventually { try await areSame(mac, phone) })
        phone.radio.sleep()
        try await Task.sleep(for: .seconds(6))
        try await mac.device.copy(["in the night"])
        #expect(try await eventually(.seconds(2)) { try await areSame(mac, phone) })
        #expect(mac.radio.rings == 1)
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    /// A phone falls asleep while it sends a picture. The Mac wakes it for the rest of it.
    @Test func aPhoneThatFallsAsleepSendsTheRestOfAnOriginal() async throws {
        let (ether, key) = (Ether(speed: 1_000_000), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key), try member("phone", 2, .phone, ether, key))
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        try #require(try await eventually { try await areSame(mac, phone) })
        let picture = Data((0..<1_500_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        await phone.device.log.put(picture, for: "picture")
        let changes = try await phone.device.replica.edit { editor in
            let blob = Clip.Blob(size: picture.count, digest: Data(SHA256.hash(data: picture)))
            try editor.write(Clip(id: "picture", content: .init(kind: .image, type: "public.png", text: "", blob: blob, device: "phone"), used: Date()), copied: true)
        }
        await phone.device.link.push(changes)
        try #require(try await eventually { try await areSame(mac, phone) })
        let resting = Task { try await phone.device.link.rest() }

        let part = OSAllocatedUnfairLock(initialState: 0.0)
        async let first = mac.device.link.blob("picture") { fraction in part.withLock { $0 = fraction } }
        try #require(try await eventually { part.withLock { $0 } > 0.3 })
        phone.radio.sleep()
        #expect(try await first == nil)
        // The phone comes back for it, and what the Mac has is not sent again.
        #expect(try await eventually(.seconds(3)) { await mac.device.log.peers == ["phone": .bluetooth] })
        let begin = OSAllocatedUnfairLock(initialState: [Double]())
        let file = try #require(try await mac.device.link.blob("picture") { fraction in begin.withLock { $0.append(fraction) } })
        #expect(try Data(contentsOf: file) == picture)
        #expect(begin.withLock { $0.first ?? 0 } > 0.3)
        try await resting.value

        // Nobody has this one. The caller chooses when it is asked for, and only then the phone is woken.
        try await phone.device.replica.edit { editor in
            try editor.write(Clip(id: "lost", content: .init(kind: .image, type: "public.png", text: "", blob: .init(size: 10), device: "phone"), used: Date()), copied: true)
        }
        await phone.device.link.push()
        try #require(try await eventually { try await areSame(mac, phone) })
        try #require(try await eventually(.seconds(8)) { await mac.device.log.peers.isEmpty })
        let rings = mac.radio.rings
        #expect(try await mac.device.link.blob("lost") == nil)
        #expect(mac.radio.rings == rings)
        #expect(try await mac.device.link.blob("lost", fromCloud: { nil }) == nil)
        #expect(mac.radio.rings == rings + 1)
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    /// The person opens the clips on the Mac. A phone that rests comes by, and brings what it has kept.
    @Test func aMacWakesAPhoneThatHasSomething() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key), try member("phone", 2, .phone, ether, key))
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        #expect(try await eventually { try await areSame(mac, phone) })
        try await phone.device.link.rest()
        #expect(try await eventually { await mac.device.log.peers.isEmpty })

        // Nothing tells the Mac about it: on the phone the app does not run.
        try await phone.device.copy(["kept on the phone"])
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await mac.device.texts.contains("kept on the phone") == false)
        await mac.device.link.wakeOthers()
        #expect(try await eventually { try await mac.device.texts.contains("kept on the phone") })
        #expect(mac.radio.rings == 1)
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    /// A phone that rests is woken for a message to it, and not for one to all devices.
    @Test func onlyAMessageToADeviceWakesIt() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key), try member("phone", 2, .phone, ether, key))
        try await introduce([mac, phone])
        try await mac.device.link.start()
        try await phone.device.link.start()
        #expect(try await eventually { try await areSame(mac, phone) })
        try await phone.device.link.rest()
        #expect(try await eventually { await mac.device.log.peers.isEmpty })

        let desk = RelayMessage(from: "mac", to: "", body: .desk(RelayDesk(models: [], selected: nil, chats: [])))
        await #expect(throws: (any Error).self) { try await mac.device.link.send(desk) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(mac.radio.rings == 0)

        let stop = RelayMessage(from: "mac", to: "phone", body: .stop(request: ""))
        await #expect(throws: (any Error).self) { try await mac.device.link.send(stop) }
        #expect(try await eventually { mac.radio.rings == 1 })
        // The phone has come. Now the message arrives.
        #expect(try await eventually { await mac.device.log.peers == ["phone": .bluetooth] })
        try await mac.device.link.send(stop)
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    @Test func aPhoneJoinsWithACode() async throws {
        let ether = Ether()
        let (mac, phone) = (try member("mac", 1, .mac, ether, nil), try member("phone", 2, .phone, ether, nil))
        try await introduce([mac, phone])
        try await mac.device.copy(["a"])
        try await mac.device.link.start()
        try await phone.device.link.start()
        #expect(mac.radio.starts + phone.radio.starts == 0)
        let code = try await mac.device.link.makeOffer()
        #expect(try await eventually { mac.radio.isAdvertising?.service == BluetoothIDs(key: code.secret, day: NearbyName.day(Date())).service })
        #expect(try await phone.device.link.join(code) == "mac")
        #expect(try await eventually { try await areSame(mac, phone) })
        #expect(await mac.device.log.joined == ["phone"])
        await mac.device.link.stop()
        await phone.device.link.stop()
    }

    /// There is no Mac that advertises. The device that shows the code does it as long as it shows it.
    @Test(arguments: [DeviceProfile.Model.tablet, .mac]) func aPhoneShowsACode(guest: DeviceProfile.Model) async throws {
        let ether = Ether()
        let (phone, other) = (try member("phone", 1, .phone, ether, nil), try member("other", 2, guest, ether, nil))
        try await introduce([phone, other])
        try await phone.device.copy(["a"])
        for member in [phone, other] { try await member.device.link.start() }
        let code = try await phone.device.link.makeOffer()
        #expect(try await eventually { phone.radio.isAdvertising != nil })
        #expect(try await other.device.link.join(code) == "phone")
        #expect(try await eventually { await phone.device.log.joined == ["other"] })
        #expect(try await eventually { phone.radio.isAdvertising == nil })
        if guest == .mac {
            // From now on the phone finds the Mac.
            #expect(try await eventually { try await other.device.texts == ["a"] })
        }
        for member in [phone, other] { await member.device.link.stop() }
    }

    /// The two are connected with the key of iCloud, or the Mac refuses it. The code is used all the same.
    @Test(arguments: [true, false]) func aDeviceInReachScansACode(isConnected: Bool) async throws {
        let (ether, cloud) = (Ether(), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, nil), try member("phone", 2, .phone, ether, nil))
        try await introduce([mac, phone])
        await phone.device.link.setVault(NearbyVault(current: cloud))
        await mac.device.link.setVault(isConnected ? NearbyVault(current: cloud) : NearbyVault(current: VaultKey(), former: [cloud]))
        for member in [mac, phone] { try await member.device.link.start() }
        #expect(try await eventually { phone.radio.opened > 0 })
        if isConnected { #expect(try await eventually { await phone.device.log.peers.count == 1 }) }
        #expect(try await phone.device.link.join(mac.device.link.makeOffer(), within: .seconds(10)) == "mac")
        #expect(try await eventually { await (phone.device.log.peers.count, mac.device.log.peers.count) == (1, 1) })
        for member in [mac, phone] { await member.device.link.stop() }
    }

    /// One advertisement has room for one id, so two secrets take turns.
    @Test func aMacWithTwoKeysIsFoundByBoth() async throws {
        let (ether, paired, cloud) = (Ether(), VaultKey(), VaultKey())
        let mac = try member("mac", 1, .mac, ether, paired)
        let (phone, tablet) = (try member("phone", 2, .phone, ether, nil), try member("tablet", 3, .tablet, ether, paired))
        await mac.device.link.setVault(NearbyVault(current: cloud))
        await phone.device.link.setVault(NearbyVault(current: cloud))
        try await phone.device.copy(["a"])
        for member in [mac, phone, tablet] { try await member.device.link.start() }
        #expect(try await eventually { try await tablet.device.texts == ["a"] })
        for member in [mac, phone, tablet] { await member.device.link.stop() }
    }

    @Test func theAppHearsWhyBluetoothDoesNotWork() async throws {
        let (ether, key) = (Ether(), VaultKey())
        let (mac, phone) = (try member("mac", 1, .mac, ether, key), try member("phone", 2, .phone, ether, key))
        for member in [mac, phone] { try await member.device.link.start() }
        #expect(try await eventually { await phone.device.log.bluetooth.last == .connected })
        for (power, state) in [(RadioEvent.Power.off, BluetoothState.off), (.notAllowed, .notAllowed), (.unsupported, .unsupported)] {
            ether.setPower(phone.radio, power)
            #expect(try await eventually { await phone.device.log.bluetooth.last == state })
        }
        ether.setPower(phone.radio, .on)
        #expect(try await eventually { await phone.device.log.bluetooth.last == .connected })
        #expect(try await eventually { await mac.device.log.peers == ["phone": .bluetooth] })
        for member in [mac, phone] { await member.device.link.stop() }
    }

    /// A Mac is connecting to another one that it knows under a shared key when the person scans the code of that
    /// one, and when the join is over it connects for the shared key again. What the radio says about the connection
    /// for one key is not taken for the one that this Mac is making now for the other key.
    @Test func connectionsForTwoKeysAreNotMixedUp() async throws {
        let (shared, code, other) = (VaultKey(), VaultKey(), UUID())
        let radio = Script()
        let served = Served()
        var timing = Self.timing
        timing.retry = .seconds(60)
        let finder = BluetoothFinder(radio, isHost: true, timing: timing) { _, role, _ in
            if case .caller(let key) = role { await served.add(key) }
            return nil
        } report: { _ in }
        func service(_ key: VaultKey) -> UUID { BluetoothIDs(key: key, day: NearbyName.day(Date())).service }
        func connects(for key: VaultKey) -> Bool {
            if case .connect(other, let services) = radio.calls.last { services.contains(service(key)) } else { false }
        }

        await finder.follow(FinderPlan(keys: [shared]))
        radio.send(.power(.on))
        radio.send(.found(other))
        #expect(try await eventually { connects(for: shared) })
        await finder.follow(FinderPlan(keys: [shared], scanned: code))
        #expect(connects(for: code) && !connects(for: shared))
        var start = radio.calls.count
        radio.send(.connected(other, service: service(shared), name: ""))
        radio.send(.connected(other, service: service(code), name: ""))
        #expect(try await eventually { radio.calls.contains(.open(other)) })
        #expect(Array(radio.calls[start...]) == [.open(other)])
        radio.send(.opened(other, Pipe.pair().0))
        #expect(try await eventually { await served.keys == [code] })

        await finder.follow(FinderPlan(keys: [shared]))
        radio.send(.found(other))
        #expect(try await eventually { connects(for: shared) })
        start = radio.calls.count
        radio.send(.connected(other, service: service(code), name: ""))
        radio.send(.connected(other, service: service(shared), name: "~"))
        #expect(try await eventually { radio.calls.count > start })
        #expect(Array(radio.calls[start...]) == [.open(other)])
        radio.send(.opened(other, Pipe.pair().0))
        #expect(try await eventually { await served.keys == [code, shared] })
        await finder.follow(FinderPlan())
    }

    /// A radio that answers only what the test sends, and remembers what it was asked.
    private final class Script: BluetoothRadio, @unchecked Sendable {
        enum Call: Equatable {
            case connect(UUID, Set<UUID>)
            case disconnect(UUID)
            case open(UUID)
        }

        private let lock = NSLock()
        private var handle: (@Sendable (RadioEvent) -> Void)?
        private var made: [Call] = []

        var calls: [Call] { lock.withLock { made } }

        func send(_ event: RadioEvent) { lock.withLock { handle }?(event) }

        /// The finder consumes events in order. A fresh device gives us an observable reply even
        /// when the previous event should have been ignored.
        func waitForEarlierEvents() async throws {
            let marker = UUID()
            send(.restored([marker]))
            try #require(try await eventually { self.calls.contains { if case .connect(marker, _) = $0 { true } else { false } } })
        }

        func start(_ handle: @escaping @Sendable (RadioEvent) -> Void) { lock.withLock { self.handle = handle } }
        func stop() { lock.withLock { handle = nil } }
        func advertise(_ ids: [BluetoothIDs], name: String, isQuiet: Bool) {}
        func ring(_ central: UUID) {}
        func listen(_ peripheral: UUID, service: UUID) {}
        func scan(for ids: [BluetoothIDs]) {}
        func checkLinks(for ids: [BluetoothIDs]) {}
        func connect(_ peripheral: UUID, for ids: [BluetoothIDs]) { lock.withLock { made.append(.connect(peripheral, Set(ids.map(\.service)))) } }
        func disconnect(_ peripheral: UUID) { lock.withLock { made.append(.disconnect(peripheral)) } }
        func open(_ peripheral: UUID) { lock.withLock { made.append(.open(peripheral)) } }
    }

    private actor Served {
        private(set) var keys: [VaultKey] = []
        func add(_ key: VaultKey) { keys.append(key) }
    }

    @Test func theIDsTellOnlyTheOwner() {
        let key = VaultKey()
        let ids = BluetoothIDs(key: key, day: 1)
        #expect(ids == BluetoothIDs(key: key, day: 1))
        #expect(Set([ids.service, ids.card, ids.bell]).count == 3)
        for other in [BluetoothIDs(key: key, day: 2), BluetoothIDs(key: VaultKey(), day: 1)] {
            #expect(Set([ids.service, ids.card, ids.bell]).isDisjoint(with: [other.service, other.card, other.bell]))
        }
        #expect(ids.service.uuidString.dropFirst(14).first == "4")
        let card = BluetoothCard(channel: 0x1234, name: "0123456789ab")
        #expect(BluetoothCard(card.data) == card && card.data.count == 14)
        #expect(BluetoothCard(Data([1, 2, 3])) == nil)
    }
}
