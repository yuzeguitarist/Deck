// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

/// Whole links over connections in memory: no cloud, no network, no radio.
@Suite(.timeLimit(.minutes(2)))
struct NearbyLinkTests {
    private let key = VaultKey()

    private func start(_ devices: Device...) async throws {
        for device in devices { try await device.link.start() }
    }

    private func stop(_ devices: Device...) async {
        for device in devices { await device.link.stop() }
    }

    private func areSame(_ a: Device, _ b: Device) async throws -> Bool { try await a.everything == b.everything }

    /// Whether nothing is sent any more, in the end.
    private func isQuiet(_ room: Room, _ way: NearbyWay) async throws -> Bool {
        try await eventually {
            let before = await room.written(way)
            try await Task.sleep(for: .milliseconds(200))
            return await room.written(way) == before
        }
    }

    @Test(arguments: [NearbyWay.network, .bluetooth]) func twoDevicesSyncCompletelyWithoutAnyCloud(way: NearbyWay) async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, ways: [way], paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [way], paired: key)
        try await mac.copy((0..<700).map { "from the Mac \($0)" })
        try await phone.copy((0..<300).map { "from the phone \($0)" })
        try await mac.delete("from the Mac 5")
        try await start(mac, phone)
        #expect(try await eventually { try await areSame(mac, phone) })
        #expect(try await mac.texts.count == 999)
        #expect(await mac.log.peers == ["phone": way])

        #expect(try await eventually { await (mac.link.isCaughtUp, phone.link.isCaughtUp) == (true, true) })
        #expect(await (mac.link.isPaired(with: "phone"), mac.link.isPaired(with: "tablet")) == (true, false))

        // What happens while they are connected.
        try await phone.copy(["copied now"])
        try await phone.delete("from the Mac 6")
        try await mac.copy(["and here"])
        #expect(try await eventually { try await areSame(mac, phone) })
        #expect(try await phone.texts.contains("and here"))
        #expect(try await mac.texts.contains("from the Mac 6") == false)
        await stop(mac, phone)
        #expect(try await eventually { await mac.log.peers.isEmpty })
    }

    @Test func changesReachAThirdDeviceOverTheSecond() async throws {
        let room = Room()
        let devices = try [1, 2, 3].map { try Device("device \($0)", UInt64($0), in: room, ways: [.network], paired: key) }
        await room.setReach("device 1", "device 3", .network, false)
        try await devices[0].copy(["one"])
        try await devices[2].copy(["three"])
        try await start(devices[0], devices[1], devices[2])
        #expect(try await eventually { try await areSame(devices[0], devices[2]) })
        try await devices[0].delete("three")
        #expect(try await eventually { try await devices[2].texts == ["one"] })
        // Nothing goes round: the last of them is at rest.
        #expect(try await isQuiet(room, .network))
        await stop(devices[0], devices[1], devices[2])
    }

    @Test func theNetworkComesBeforeBluetoothAndBluetoothGoesOn() async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, paired: key)
        await room.setReach("mac", "phone", .network, false)
        try await start(mac, phone)
        #expect(try await eventually { await mac.log.peers == ["phone": .bluetooth] })
        await room.setReach("mac", "phone", .network, true)
        #expect(try await eventually { await (mac.log.peers, phone.log.peers) == (["phone": .network], ["mac": .network]) })

        // Bluetooth stays connected and silent.
        try await mac.copy(["first"])
        #expect(try await eventually { try await phone.texts == ["first"] })
        #expect(try await isQuiet(room, .bluetooth))
        let silent = await room.written(.bluetooth)
        try await mac.copy((0..<50).map { "over the network \($0)" })
        try await phone.copy(["and back"])
        #expect(try await eventually { try await areSame(mac, phone) })
        #expect(await room.written(.bluetooth) == silent)

        // The phone leaves the network while the Mac copies.
        let calls = await room.calls.count
        for index in 0..<40 {
            try await mac.copy(["on the way out \(index)"])
            if index == 20 { await room.setReach("mac", "phone", .network, false) }
        }
        let start = ContinuousClock.now
        #expect(try await eventually { try await areSame(mac, phone) })
        #expect(ContinuousClock.now - start < .seconds(1))
        #expect(await mac.log.peers == ["phone": .bluetooth])
        #expect(await room.calls.count == calls, "Bluetooth had to connect again")
        #expect(await room.written(.bluetooth) > silent)
        await stop(mac, phone)
    }

    /// The network comes while Bluetooth is in the middle of a long history.
    @Test func bluetoothStopsWhenTheNetworkComes() async throws {
        let room = Room(speed: 30_000)
        let mac = try Device("mac", 1, in: room, paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, paired: key)
        await room.setReach("mac", "phone", .network, false)
        try await mac.copy((0..<1500).map { "\($0) " + noise(300).base64EncodedString() })
        try await start(mac, phone)
        #expect(try await eventually { try await phone.texts.count > 20 })
        await room.setReach("mac", "phone", .network, true)
        #expect(try await eventually { try await areSame(mac, phone) })
        try await Task.sleep(for: .seconds(1))
        let before = await room.written(.bluetooth)
        try await Task.sleep(for: .seconds(1))
        #expect(await room.written(.bluetooth) == before)
        #expect(before < 150_000, "\(before) bytes over Bluetooth")
        await stop(mac, phone)
    }

    /// Only one side notices that the network has ended. The other one hears it over Bluetooth.
    @Test func aConnectionThatOnlyLooksOpenIsGivenUp() async throws {
        let keys = key
        let mac = try Device("mac", 1, paired: keys) { _, _, _ in NoFinder() }
        let phone = try Device("phone", 2, model: .phone, paired: keys) { _, _, _ in NoFinder() }
        try await start(mac, phone)
        func connect(_ a: Pipe, _ b: Pipe) -> [Task<String?, Never>] {
            [Task { await phone.link.serve(a, as: .caller(keys)) }, Task { await mac.link.serve(b, as: nil) }]
        }
        let (slowA, slowB) = Pipe.pair(.bluetooth)
        let (fastA, fastB) = Pipe.pair(.network)
        let (farA, farB) = Pipe.pair(.network)
        let tasks = connect(slowA, slowB) + connect(fastA, farB)
        // What lies between the two ends of the network.
        let wire = [Task { try await Self.carry(from: fastB, to: farA) }, Task { try await Self.carry(from: farA, to: fastB) }]
        #expect(try await eventually { await (mac.log.peers, phone.log.peers) == (["phone": .network], ["mac": .network]) })
        try await mac.copy(["over the network"])
        #expect(try await eventually { try await phone.texts == ["over the network"] })
        fastA.close()
        #expect(try await eventually(.seconds(2)) { await mac.log.peers == ["phone": .bluetooth] })
        try await mac.copy(["over Bluetooth"])
        #expect(try await eventually(.seconds(2)) { try await areSame(mac, phone) })
        await stop(mac, phone)
        for task in wire { task.cancel() }
        farA.close()
        fastB.close()
        for task in tasks { _ = await task.value }
    }

    private static func carry(from: Pipe, to: Pipe) async throws {
        while !Task.isCancelled { try await to.write(from.read(1)) }
    }

    private struct NoFinder: NearbyFinder { func follow(_ plan: FinderPlan) async {} }

    @Test func aNewConnectionOfTheSameKindReplacesTheOldOne() async throws {
        let keys = key
        let mac = try Device("mac", 1, paired: keys) { _, _, _ in NoFinder() }
        let phone = try Device("phone", 2, model: .phone, paired: keys) { _, _, _ in NoFinder() }
        try await start(mac, phone)
        var old: Task<String?, Never>?
        for round in 0..<5 {
            let (a, b) = Pipe.pair()
            let call = Task { await phone.link.serve(a, as: .caller(keys)) }
            Task { await mac.link.serve(b, as: nil) }
            if let old { #expect(await old.value == "mac") }
            old = call
            try await mac.copy(["round \(round)"])
            #expect(try await eventually { try await areSame(mac, phone) })
        }
        #expect(await mac.log.peers == ["phone": .network])
        await stop(mac, phone)
    }

    /// Other devices do not have the newest suite yet, and other people do not have the key.
    @Test func olderDevicesConnectAndStrangersDoNot() async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, paired: key, profile: .test(SuitePolicy(offered: [.madeUp], accepted: [.quick])))
        let old = try Device("old", 2, in: room, paired: key, profile: .test(SuitePolicy(offered: [.quick])))
        let stranger = try Device("stranger", 3, in: room, paired: VaultKey())
        try await mac.copy(["a"])
        try await start(mac, old, stranger)
        #expect(try await eventually { try await old.texts == ["a"] })
        #expect(try await stranger.texts.isEmpty)
        #expect(await stranger.log.peers.isEmpty)
        await stop(mac, old, stranger)
    }

    @Test func aDeviceWithBothKeysConnectsThoseThatHaveOne() async throws {
        let room = Room()
        let (cloud, paired) = (VaultKey(), VaultKey())
        let mac = try Device("mac", 1, in: room, ways: [.network], paired: paired)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.network])
        let tablet = try Device("tablet", 3, in: room, model: .tablet, ways: [.network], paired: paired)
        await mac.link.setVault(NearbyVault(current: cloud))
        await phone.link.setVault(NearbyVault(current: cloud))
        try await start(mac, phone, tablet)
        try await phone.copy(["from the phone"])
        #expect(try await eventually { try await tablet.texts == ["from the phone"] })
        await mac.link.setVault(NearbyVault())
        #expect(try await eventually { await mac.log.peers == ["tablet": .network] })
        await stop(mac, phone, tablet)
    }

    // MARK: Messages

    @Test func messagesArriveOverEitherWay() async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, paired: key)
        let question = RelayMessage(from: "phone", to: "mac", body: .ask(RelayQuestion(text: "?")))
        await #expect(throws: (any Error).self) { try await phone.link.send(question) }
        await room.setReach("mac", "phone", .network, false)
        try await start(mac, phone)
        #expect(try await eventually { await (mac.log.peers, phone.log.peers) == (["phone": .bluetooth], ["mac": .bluetooth]) })
        await room.setReach("mac", "phone", .network, true)
        #expect(try await eventually { await phone.log.peers == ["mac": .network] })
        try await phone.link.send(question)
        #expect(await mac.log.relays.map(\.id) == [question.id])
        await room.setReach("mac", "phone", .network, false)
        let report = RelayMessage(from: "mac", to: "phone", body: .report(RelayReport(request: question.id, state: .done)))
        try await mac.link.send(report)
        #expect(await phone.log.relays.map(\.id) == [report.id])
        // For everybody, and for somebody who is not there.
        try await mac.link.send(RelayMessage(from: "mac", to: "", body: .desk(RelayDesk(models: [], selected: nil, chats: []))))
        await #expect(throws: (any Error).self) { try await mac.link.send(RelayMessage(from: "mac", to: "tablet", body: .stop(request: ""))) }
        await stop(mac, phone)
    }

    /// Reports come faster than Bluetooth takes them. Those in between are left out.
    @Test func aSlowWayGetsTheNewestReport() async throws {
        let room = Room(speed: 30_000)
        let mac = try Device("mac", 1, in: room, ways: [.bluetooth], paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.bluetooth], paired: key)
        try await start(mac, phone)
        #expect(try await eventually { await mac.log.peers == ["phone": .bluetooth] })
        var dice = Dice(1)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for revision in 1...30 {
                let text = String((0..<3000).map { _ in Character(UnicodeScalar(UInt8(33 + dice.roll(90)))) })
                let report = RelayReport(request: "r", revision: revision, state: revision == 30 ? .done : .running, entries: [.init(id: "1", role: .assistant, text: text)])
                group.addTask { try await mac.link.send(RelayMessage(from: "mac", to: "phone", body: .report(report))) }
                try await Task.sleep(for: .milliseconds(10))
            }
            try await group.waitForAll()
        }
        let reports = await phone.log.relays.compactMap { if case .report(let report) = $0.body { report } else { nil } }
        #expect(reports.last?.state == .done)
        #expect(reports.count < 15, "all \(reports.count) reports were sent")
        await stop(mac, phone)
    }

    // MARK: Large data

    private func picture(_ data: Data, on device: Device, id: String = "picture", size: Int? = nil) async throws {
        try await device.replica.edit {
            try $0.write(Clip(id: id, content: .init(kind: .image, type: "public.png", text: "", blob: .init(size: size ?? data.count)), used: Date()), copied: true)
        }
        await device.log.put(data, for: id)
        await device.link.push()
    }

    private func noise(_ count: Int) -> Data {
        var dice = Dice(count)
        return Data((0..<count).map { _ in UInt8(truncatingIfNeeded: dice.next()) })
    }

    /// What the link brings, read from its file, which the app would move away.
    private func download(_ id: String, to device: Device) async throws -> Data? {
        guard let file = try await device.link.blob(id) else { return nil }
        #expect(file.path.hasPrefix(device.partials.path))
        defer { try? FileManager.default.removeItem(at: file) }
        return try Data(contentsOf: file)
    }

    @Test func originalsComeFromWhoHasThem() async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, paired: key)
        let other = try Device("other", 2, in: room, paired: key)
        let phone = try Device("phone", 3, in: room, model: .phone, paired: key)
        let data = noise(3_000_000)
        try await picture(data, on: mac)
        try await start(mac, other, phone)
        #expect(try await eventually { try await (phone.everything.count, other.everything.count) == (1, 1) })
        #expect(try await eventually { await phone.log.peers == ["mac": .network, "other": .network] })
        #expect(try await download("picture", to: phone) == data)
        #expect(try await download("unknown", to: phone) == nil)

        // The data does not fit what the clip says.
        try await picture(noise(1000), on: mac, id: "wrong", size: 999)
        #expect(try await eventually { try await phone.everything.count == 2 })
        #expect(try await download("wrong", to: phone) == nil)
        await stop(mac, other, phone)
    }

    @Test func bluetoothTakesOriginalsUpToALimit() async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, ways: [.bluetooth], paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.bluetooth], paired: key)
        let limit = Exchange.Limits.of(.bluetooth).blob
        try await picture(noise(limit), on: mac, id: "fits")
        try await picture(noise(limit + 1), on: mac, id: "too large")
        try await start(mac, phone)
        #expect(try await eventually { try await phone.everything.count == 2 })
        #expect(try await download("fits", to: phone)?.count == limit)
        let before = await room.written(.bluetooth)
        #expect(try await download("too large", to: phone) == nil)
        #expect(await room.written(.bluetooth) == before)
        await stop(mac, phone)
    }

    @Test func aDownloadThatNobodyWantsAnyMoreEnds() async throws {
        let room = Room(speed: 30_000)
        let mac = try Device("mac", 1, in: room, ways: [.bluetooth], paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.bluetooth], paired: key)
        try await picture(noise(600_000), on: mac)
        try await start(mac, phone)
        #expect(try await eventually { try await phone.everything.count == 1 })
        let download = Task { try await phone.link.blob("picture") }
        try await Task.sleep(for: .milliseconds(500))
        // A short message does not wait for the picture.
        let start = ContinuousClock.now
        try await mac.link.send(RelayMessage(from: "mac", to: "phone", body: .stop(request: "x")))
        #expect(ContinuousClock.now - start < .milliseconds(900))
        download.cancel()
        await #expect(throws: (any Error).self) { try await download.value }
        try await Task.sleep(for: .milliseconds(1500))
        let before = await room.written(.bluetooth)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await room.written(.bluetooth) == before)
        await stop(mac, phone)
    }

    // MARK: Background

    @Test func anAppThatRestsTakesWhatThereIsAndGoesQuiet() async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, paired: key)
        try await start(mac, phone)
        #expect(try await eventually { await mac.log.peers == ["phone": .network] })
        try await phone.copy(["right before"])
        try await phone.link.rest()
        #expect(try await mac.texts == ["right before"])
        #expect(await phone.link.peers["mac"] != .network)
        try await phone.link.start()
        #expect(try await eventually { await mac.log.peers == ["phone": .network] })
        await stop(mac, phone)
    }

    /// Without a key, or before it starts, a link does nothing that the system would ask about.
    @Test func nothingIsUsedBeforeItIsNeeded() async throws {
        final class Count: @unchecked Sendable { var made: [NearbyWay] = [] }
        let count = Count()
        let mac = try Device("mac", 1) { _, way, _ in
            count.made.append(way)
            return NoFinder()
        }
        try await mac.link.start()
        #expect(count.made.isEmpty)
        await mac.link.setWays([.network])
        await mac.link.setVault(NearbyVault(current: key))
        #expect(count.made == [.network])
        await mac.link.setWays([.network, .bluetooth])
        #expect(count.made == [.network, .bluetooth])
        await mac.link.stop()
    }
}
