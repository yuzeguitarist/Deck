// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing
import os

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

    private static let paths: [Set<NearbyWay>] = [[], [.bluetooth], [.network], [.bluetooth, .network]]

    /// What each end can actually use, independent of how its VPN or radio is configured.
    @Test(arguments: paths, paths)
    func copiesTravelBothWaysAfterEitherEndRecovers(macWays: Set<NearbyWay>, phoneWays: Set<NearbyWay>) async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, ways: macWays, paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: phoneWays, paired: key)
        try await mac.copy(["desktop"])
        try await phone.copy(["keyboard"])
        try await start(mac, phone)
        if let best = macWays.intersection(phoneWays).max() {
            #expect(try await eventually { await mac.log.peers == ["phone": best] })
            #expect(try await eventually { try await areSame(mac, phone) })
        } else {
            #expect(await room.calls.isEmpty)
            #expect(try await mac.texts == ["desktop"])
            #expect(try await phone.texts == ["keyboard"])
        }
        await mac.link.setWays(Set(NearbyWay.allCases))
        await phone.link.setWays(Set(NearbyWay.allCases))
        try await phone.copy(["another"])
        #expect(try await eventually { await mac.log.peers == ["phone": .network] })
        #expect(try await eventually { try await areSame(mac, phone) })
        #expect(try await mac.texts == ["desktop", "keyboard", "another"])
        await stop(mac, phone)
    }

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

    @Test func aRejectedPageCannotReportThatEverythingArrived() async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, ways: [.network], paired: key)
        let phone = try Device("phone", 2, in: room, ways: [.network], paired: key)
        try await mac.copy(["today"])
        try await mac.replica.edit(at: Date().addingTimeInterval(48 * 3600)) {
            try $0.set(DocumentKey(.clip, "future"), Document.content, to: Data([1]))
        }
        try await start(mac, phone)
        try #require(try await eventually { try await phone.texts.contains("today") })
        try #require(try await isQuiet(room, .network))
        #expect(try await phone.replica.seen("mac") == nil)
        #expect(await !phone.link.isCaughtUp)
        await stop(mac, phone)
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

    @Test(arguments: [DeviceProfile.Model.phone, .mac])
    func aStalledSocketDoesNotStrandANewCopy(_ model: DeviceProfile.Model) async throws {
        let room = Room()
        let a = try Device("a", 1, in: room, paired: key)
        let b = try Device("b", 2, in: room, model: model, paired: key)
        try await start(a, b)
        try #require(try await eventually { await (a.link.ways(to: "b").count, b.link.ways(to: "a").count) == (2, 2) })
        try #require(try await isQuiet(room, .bluetooth))
        let before = await room.written(.bluetooth)
        try await a.copy(["healthy"])
        try #require(try await eventually { try await b.texts.contains("healthy") })
        try await Task.sleep(for: .seconds(1))
        #expect(await room.written(.bluetooth) == before)

        for i in 0..<4 {
            try await a.copy(["warm \(i)"])
            try await b.copy(["warmed \(i)"])
            try #require(try await eventually { try await areSame(a, b) })
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(await room.written(.bluetooth) == before)
        // Matching documents can precede the return page recording the last warm copy.
        let last = try await a.replica.lastSequence()
        let place = try #require(try await a.replica.place(upTo: last))
        try #require(try await eventually { try await b.replica.seen("a") == place })
        let calls = await room.calls
        await room.pause(.network, true)
        try await a.copy(["stalled"])
        try await a.copy(["newer"])
        try await b.copy(["back"])
        let delivered = try await eventually(.seconds(2)) { try await areSame(a, b) }
        #expect(delivered)
        #expect(try await b.replica.seen("a") == place)
        #expect(await room.calls == calls)
        await room.pause(.network, false)
        #expect(try await eventually { try await b.replica.seen("a") != place })
        #expect(try await eventually { try await areSame(a, b) })
        #expect(try await isQuiet(room, .network))
        #expect(try await isQuiet(room, .bluetooth))
        await stop(a, b)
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
        while !Task.isCancelled { try await to.write(from.readAvailable()) }
    }

    private struct NoFinder: NearbyFinder { func follow(_ plan: FinderPlan) async {} }

    @Test func aStoppedRefreshCannotRestartDiscovery() async throws {
        actor Finder: NearbyFinder {
            let pauses: Bool
            private(set) var starts = 0
            private var pending: CheckedContinuation<Void, Never>?

            init(pauses: Bool) { self.pauses = pauses }

            func follow(_ plan: FinderPlan) async {
                guard !plan.isEmpty, !plan.isResting else { return }
                starts += 1
                if pauses { await withCheckedContinuation { pending = $0 } }
            }

            func finish() { pending?.resume() }
        }
        let radio = Finder(pauses: true)
        let network = Finder(pauses: false)
        let phone = try Device("phone", 2, model: .phone, paired: key) { _, way, _ in
            way == .bluetooth ? radio : network
        }
        try await phone.link.rest()
        let waking = Task { await phone.link.refresh() }
        try #require(try await eventually { await radio.starts == 1 })
        await phone.link.stop()
        waking.cancel()
        await radio.finish()
        await waking.value
        #expect(await network.starts == 0)
    }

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
        #expect(limit == 8 * 1024 * 1024)
        try await picture(Data(repeating: 3, count: limit), on: mac, id: "fits")
        try await picture(Data(repeating: 4, count: limit + 1), on: mac, id: "too large")
        try await start(mac, phone)
        #expect(try await eventually { try await phone.everything.count == 2 })
        #expect(try await download("fits", to: phone)?.count == limit)
        let before = await room.written(.bluetooth)
        #expect(try await download("too large", to: phone) == nil)
        #expect(await room.written(.bluetooth) == before)
        await stop(mac, phone)
    }

    @Test(arguments: [CloudOriginals.Network.constrained, .expensive, .offline])
    func aMeteredOrBrokenCloudDoesNotPreemptBluetooth(_ path: CloudOriginals.Network) async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, ways: [.bluetooth], paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.bluetooth], paired: key)
        defer { try? FileManager.default.removeItem(at: mac.partials) }
        let data = Data(repeating: 5, count: 2 * 1024 * 1024 + 1)
        try await picture(data, on: phone)
        await mac.link.setCloudNetwork(path)
        try await start(mac, phone)
        try #require(try await eventually { try await mac.replica.blob(of: "picture") != nil })
        let fallback = mac.partials.appending(path: "cloud")
        let file = try #require(try await mac.link.blob("picture", fromCloud: { fallback }))
        #expect(file != fallback)
        if file != fallback { #expect(try Data(contentsOf: file) == data) }
        await phone.link.stop()
        try #require(try await eventually { await mac.link.peers.isEmpty })
        #expect(try await mac.link.blob("picture", fromCloud: { fallback }) == fallback)
        await mac.link.stop()
    }

    @Test(arguments: [false, true]) func aPictureSavedByTheKeyboardFitsOnBluetooth(restingPeer: Bool) async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, ways: [.bluetooth], paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.bluetooth], paired: key)
        let data = Data(repeating: 5, count: 2 * 1024 * 1024 + 1)
        try await picture(data, on: phone)
        try await start(mac, phone)
        try #require(try await eventually { try await mac.everything.count == 1 })
        // A third device can wake without having the picture. That does not slow down the other two.
        let tablet = try Device("tablet", 3, in: room, model: .tablet, ways: [.bluetooth], paired: key)
        if restingPeer { try await tablet.link.rest() }
        let wake = Task { if restingPeer { await tablet.link.refresh() } }
        if restingPeer { try #require(try await eventually { await mac.link.peers["tablet"] == .bluetooth }) }
        // A faster source wins, even while the Bluetooth connection works.
        let cached = mac.partials.appending(path: "from-cloud")
        try FileManager.default.createDirectory(at: mac.partials, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: mac.partials) }
        try data.write(to: cached)
        let first = try await mac.link.blob("picture", fromCloud: { cached })
        #expect(first == cached)
        // A refused or unreachable cloud cannot keep a paired device from sending it.
        let file = try #require(try await mac.link.blob("picture", fromCloud: { throw ChannelError.closed }))
        #expect(try Data(contentsOf: file) == data)
        await wake.value
        await stop(mac, phone, tablet)
    }

    /// An idle Bluetooth route closes in three seconds during a wake. The cloud may take longer.
    @Test(arguments: [false, true])
    func aBriefWakeUsesBluetoothBeforeWaitingForCloud(phoneSends: Bool) async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, ways: [.bluetooth], paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.bluetooth], paired: key)
        let (source, receiver) = phoneSends ? (phone, mac) : (mac, phone)
        let data = Data(repeating: 3, count: 4 * 1024 * 1024)
        try await picture(data, on: source)
        try await phone.link.rest()
        try await mac.link.start()
        let wake = Task { await phone.link.refresh() }
        try #require(try await eventually { try await receiver.everything.count == 1 })
        let file = try await receiver.link.blob("picture", fromCloud: {
            try await Task.sleep(for: .seconds(5))
            return nil
        })
        if let file {
            defer { try? FileManager.default.removeItem(at: file) }
            #expect(try Data(contentsOf: file) == data)
        } else {
            Issue.record("Missed the available Bluetooth transfer during a wake")
        }
        await wake.value
        await stop(mac, phone)
    }

    @Test func aCloudMissUsesTheCurrentBluetoothRoute() async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, ways: [.bluetooth], paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.bluetooth], paired: key)
        let data = Data(repeating: 2, count: 2 * 1024 * 1024 + 1)
        try await picture(data, on: phone)
        try await start(mac, phone)
        try #require(try await eventually { try await mac.everything.count == 1 })
        let file = try await mac.link.blob("picture", fromCloud: {
            await room.setReach("mac", "phone", .bluetooth, false)
            try #require(try await eventually { await mac.link.peers.isEmpty })
            await room.setReach("mac", "phone", .bluetooth, true)
            try #require(try await eventually { await mac.link.peers["phone"] == .bluetooth })
            return nil
        })
        if let file {
            defer { try? FileManager.default.removeItem(at: file) }
            #expect(try Data(contentsOf: file) == data)
        } else {
            Issue.record("Tried a closed Bluetooth connection after the peer reconnected")
        }
        await stop(mac, phone)
    }

    @Test func aLiveButStalledSocketDoesNotKeepAnOriginalFromBluetooth() async throws {
        let room = Room()
        let a = try Device("a", 1, in: room, paired: key)
        let b = try Device("b", 2, in: room, model: .phone, paired: key)
        let data = Data(repeating: 9, count: 300_000)
        try await picture(data, on: a)
        try await start(a, b)
        try #require(try await eventually { try await b.replica.blob(of: "picture") != nil })
        try #require(try await eventually { await b.link.ways(to: "a").count == 2 })
        await room.pause(.network, true)
        let download = Task { try await self.download("picture", to: b) }
        let sent = try await eventually(.seconds(3)) { await room.written(.bluetooth) > data.count }
        await room.pause(.network, false)
        #expect(sent)
        #expect(try await download.value == data)
        await stop(a, b)
    }

    @Test func aNetworkCutContinuesTheSameDownloadOverBluetooth() async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, paired: key)
        let data = Data(repeating: 7, count: 6 * 1024 * 1024)
        try await picture(data, on: mac)
        try await start(mac, phone)
        try #require(try await eventually { try await phone.everything.count == 1 })
        try #require(try await eventually { await phone.log.peers["mac"] == .network })
        try #require(try await eventually { await room.written(.bluetooth) > 0 })
        try #require(try await isQuiet(room, .bluetooth))
        let before = await room.written(.bluetooth)
        let file = try #require(try await phone.link.blob("picture") { progress in
            if (0.1..<0.11).contains(progress) { Task { await room.setReach("mac", "phone", .network, false) } }
        })
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try Data(contentsOf: file) == data)
        let bytes = await room.written(.bluetooth) - before
        #expect(bytes > 0 && bytes < data.count)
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

    @Test func aWakeWithoutBluetoothExchangesBothWaysWhileTheAppRuns() async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, ways: [.network], paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.network], paired: key)
        try await mac.link.start()
        try await phone.link.rest()
        await room.setReach("mac", "phone", .network, false)
        try await phone.copy(["keyboard"])
        try await mac.copy(["desktop"])
        let wake = Task { await phone.link.refresh() }
        // A VPN switch can take longer than the silence that closes an idle connection.
        try await Task.sleep(for: .milliseconds(3500))
        #expect(await mac.log.peers.isEmpty)
        await room.setReach("mac", "phone", .network, true)
        await wake.value
        #expect(try await phone.texts.contains("desktop"))
        #expect(try await mac.texts.contains("keyboard"))
        #expect(try await eventually { await mac.log.peers.isEmpty })
        let calls = await room.calls.count
        try await Task.sleep(for: .milliseconds(200))
        #expect(await room.calls.count == calls)
        await stop(mac, phone)
    }

    /// The phone is up to date before the Mac has its copy. Suspension at the end of the wake
    /// cannot leave that copy waiting for the cloud grace period.
    @Test func aLateBluetoothWakeFinishesSendingEvenWhenThereIsNothingToReceive() async throws {
        let room = Room()
        await room.setReach("mac", "phone", .bluetooth, false)
        let mac = try Device("mac", 1, in: room, ways: [.bluetooth])
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.bluetooth])
        await mac.link.setVault(NearbyVault(current: key))
        await phone.link.setVault(NearbyVault(current: key))
        await phone.link.setCloudWorks(true)
        let text = String(repeating: "b", count: 18_000)
        try await phone.replica.edit { editor in
            let content = Clip.Content(kind: .text, type: "public.utf8-plain-text", text: text, device: "phone")
            try editor.write(Clip(id: "keyboard", content: content, used: .now), copied: true)
        }
        try await mac.link.start()
        try await phone.link.rest()
        let wake = Task { await phone.link.refresh() }
        try await Task.sleep(for: .milliseconds(2400))
        await room.setReach("mac", "phone", .bluetooth, true)
        await wake.value
        #expect(try await mac.texts.contains(text))
        await stop(mac, phone)
    }

    @Test func aCancelledRefreshDoesNotPutTheForegroundAppToSleep() async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, ways: [.network], paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.network], paired: key)
        try await mac.link.start()
        try await phone.link.rest()
        let wake = Task { await phone.link.refresh() }
        try #require(try await eventually { await phone.log.peers["mac"] == .network })
        try await phone.link.start()
        wake.cancel()
        await wake.value
        try await mac.copy(["after"])
        #expect(try await eventually { try await phone.texts.contains("after") })
        #expect(await room.calls.count == 1)
        await stop(mac, phone)
    }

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

    @Test func aHandshakeThatFinishesAfterRestDoesNotReopenTheNetwork() async throws {
        let mac = try Device("mac", 1, in: Room(), paired: key)
        let phone = try Device("phone", 2, in: Room(), model: .phone, paired: key)
        try await start(mac, phone)
        let (left, right) = Pipe.pair()
        let progress = OSAllocatedUnfairLock(initialState: (rested: false, ended: false))
        async let call = mac.link.serve(left, as: .caller(key))
        let answer = Task {
            defer { progress.withLock { $0.ended = true } }
            return await phone.link.serve(right, as: nil) { _ in
                let rest = Task { try? await phone.link.rest() }
                rest.cancel()
                await rest.value
                progress.withLock { $0.rested = true }
            }
        }
        #expect(try await eventually { progress.withLock { $0.rested } })
        #expect(try await eventually(.seconds(2)) { progress.withLock { $0.ended } })
        #expect(await phone.link.peers.isEmpty)
        await stop(mac, phone)
        #expect(await answer.value == "mac")
        _ = await call
    }

    @Test func restRetiresTheNetworkRouteBeforeTheFinalReadReturns() async throws {
        struct LateRead: ByteChannel {
            let way = NearbyWay.network
            let pipe: Pipe
            let release = AsyncStream<Void>.makeStream()
            func write(_ data: Data) async throws { try await pipe.write(data) }
            func close() { pipe.close() }
            func read(_ count: Int) async throws -> Data {
                do { return try await pipe.read(count) } catch {
                    for await _ in release.stream {}
                    throw error
                }
            }
        }
        let mac = try Device("mac", 1, in: Room(), paired: key)
        let phone = try Device("phone", 2, in: Room(), model: .phone, paired: key)
        try await start(mac, phone)
        let (left, right) = Pipe.pair()
        let socket = LateRead(pipe: right)
        defer { socket.release.continuation.finish() }
        let call = Task { await mac.link.serve(left, as: .caller(key)) }
        let answer = Task { await phone.link.serve(socket, as: nil) }
        try #require(try await eventually { await phone.link.peers["mac"] == .network })
        // Expire the background grace period with the read callback still in flight.
        let rest = Task { try await phone.link.rest() }
        rest.cancel()
        try await rest.value
        #expect(await phone.link.peers["mac"] == nil)
        socket.release.continuation.finish()
        _ = await (call.value, answer.value)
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

    /// CatchUp.tla: both devices lose iCloud, or only the receiver does. Bluetooth stays up.
    @Test(arguments: [true, false])
    func bluetoothReplaysTheGapWhenCloudStops(senderNotices: Bool) async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, ways: [.bluetooth])
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.bluetooth])
        await mac.link.setVault(NearbyVault(current: key))
        await phone.link.setVault(NearbyVault(current: key))
        await mac.link.setCloudWorks(true)
        try await mac.copy(["before"])
        try await start(mac, phone)
        try #require(try await eventually { try await phone.texts.contains("before") })
        try #require(try await eventually { await phone.link.isCaughtUp })
        let large = String(repeating: "a", count: 18_000)
        try await mac.replica.edit { editor in
            let content = Clip.Content(kind: .text, type: "public.utf8-plain-text", text: large, device: "mac")
            try editor.write(Clip(id: "large", content: content, used: .now), copied: true)
        }
        await mac.link.push()
        try await mac.copy(["after"])
        try #require(try await eventually { try await phone.texts.contains("after") })
        #expect(try await !phone.texts.contains(large))
        #expect(await !phone.link.isCaughtUp)

        let calls = await room.calls.count
        if senderNotices { await mac.link.setCloudWorks(false) }
        #expect(try await eventually(.seconds(3)) { try await phone.texts.contains(large) })
        #expect(try await eventually(.seconds(1)) { await phone.link.isCaughtUp })
        #expect(await room.calls.count == calls)
        #expect(try await isQuiet(room, .bluetooth))
        await stop(mac, phone)
    }

    /// The last page is empty after a reconnect with no changes or on a new, empty device.
    @Test(arguments: [NearbyWay.network, .bluetooth])
    func aQuietResumeConfirmsTheLastPage(way: NearbyWay) async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, ways: [way], paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [way], paired: key)
        try await start(mac, phone)
        try #require(try await eventually { await mac.log.peers["phone"] == way })
        try #require(try await isQuiet(room, way))
        #expect(await (mac.link.isCaughtUp, phone.link.isCaughtUp) == (true, true))
        try await mac.copy(["one"])
        try #require(try await eventually { try await areSame(mac, phone) })
        try #require(try await isQuiet(room, way))
        await room.setReach("mac", "phone", way, false)
        try #require(try await eventually { await (mac.log.peers.isEmpty, phone.log.peers.isEmpty) == (true, true) })
        await room.setReach("mac", "phone", way, true)
        try #require(try await eventually { await mac.log.peers["phone"] == way })
        try #require(try await isQuiet(room, way))
        #expect(await (mac.link.isCaughtUp, phone.link.isCaughtUp) == (true, true))
        try await phone.copy(["two"])
        #expect(try await eventually { try await areSame(mac, phone) })
        await stop(mac, phone)
    }
}
