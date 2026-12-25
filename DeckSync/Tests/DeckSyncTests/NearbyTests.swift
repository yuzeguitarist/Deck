// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Darwin
import Foundation
import Network
import Testing
import os

@testable import DeckSync

/// Single connections over the loopback interface and over streams.
@Suite(.timeLimit(.minutes(2)))
struct NearbyTests {
    /// Exercise the actual Network.framework callbacks without publishing anything on the LAN.
    @Test func aFailedBrowserOrListenerIsReplacedWhileWaitingOnesSurvive() async throws {
        let browsers = OSAllocatedUnfairLock(initialState: [NWBrowser]())
        let listeners = OSAllocatedUnfairLock(initialState: [NWListener]())
        let finder = NetworkFinder(
            startBrowser: { browser in browsers.withLock { $0.append(browser) } },
            startListener: { listener in listeners.withLock { $0.append(listener) } }
        ) { _, _, _ in nil }
        let plan = FinderPlan(keys: [VaultKey()])
        await finder.follow(plan)
        let browser = try #require(browsers.withLock { $0.first })
        let listener = try #require(listeners.withLock { $0.first })
        browser.stateUpdateHandler?(.waiting(.posix(.ENETDOWN)))
        listener.stateUpdateHandler?(.waiting(.posix(.ENETDOWN)))
        await finder.follow(plan)
        #expect(browsers.withLock { $0.count } == 1 && listeners.withLock { $0.count } == 1)
        browser.stateUpdateHandler?(.failed(.posix(.ENETDOWN)))
        listener.stateUpdateHandler?(.failed(.posix(.ENETDOWN)))
        try #require(try await eventually(.seconds(3)) {
            browsers.withLock { $0.count } == 2 && listeners.withLock { $0.count } == 2
        })
        browser.stateUpdateHandler?(.failed(.posix(.ENETDOWN)))
        listener.stateUpdateHandler?(.failed(.posix(.ENETDOWN)))
        await finder.follow(plan)
        #expect(browsers.withLock { $0.count } == 2 && listeners.withLock { $0.count } == 2)
        await finder.follow(FinderPlan())
    }

    @Test func aDeviceThatRestedForDaysHasTheNameOfToday() async throws {
        let listeners = OSAllocatedUnfairLock(initialState: [NWListener]())
        let date = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_800_000_000))
        let finder = NetworkFinder(
            startBrowser: { _ in }, startListener: { listener in listeners.withLock { $0.append(listener) } }, now: { date.withLock { $0 } }
        ) { _, _, _ in nil }
        let key = VaultKey()
        let plan = FinderPlan(keys: [key])
        func groups() -> [String?] { listeners.withLock { $0.map { $0.service?.name.flatMap(NearbyName.init)?.group } } }
        func today() -> String { NearbyName(key: key, day: NearbyName.day(date.withLock { $0 })).group }
        await finder.follow(plan)
        #expect(groups() == [today()])
        for _ in 0..<3 {
            await finder.follow(FinderPlan(keys: [key], isResting: true))
            date.withLock { $0 += 86_400 }
            await finder.follow(plan)
            #expect(groups().last == today())
        }
        // The same day keeps the announcement.
        await finder.follow(plan)
        #expect(groups().count == 4)
        await finder.follow(FinderPlan())
    }

    @Test func aGenerationThatCannotBeCountedOnFromIsRefused() throws {
        let last = ChainSecret.lastGeneration
        guard case .met(last)? = try NearbyMessage(decoding: NearbyMessage.met(generation: last).encoded()) else {
            Issue.record("the highest generation was refused")
            return
        }
        for generation in [last + 1, .max] {
            #expect(throws: WireError.self) { try NearbyMessage(decoding: NearbyMessage.met(generation: generation).encoded()) }
            #expect(throws: WireError.self) { try NearbyMessage(decoding: NearbyMessage.key(VaultKey(), generation: generation).encoded()) }
        }
    }

    @Test func aBlackholedTCPConnectionCanGiveWayToBluetooth() throws {
        let options = try #require(SocketChannel.parameters.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options)
        #expect(options.connectionDropTime > 0 && options.connectionDropTime <= 10)
        #expect(options.persistTimeout > 0 && options.persistTimeout <= 15)
    }

    /// Only this Mac can reach it, so the firewall does not ask.
    static func listener() throws -> NWListener {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        return try NWListener(using: parameters)
    }

    /// Two ends of a TCP connection: the real sockets.
    static func sockets() async throws -> (SocketChannel, SocketChannel) {
        let listener = try listener()
        let (connections, incoming) = AsyncStream.makeStream(of: NWConnection.self)
        listener.newConnectionHandler = { incoming.yield($0) }
        let (ports, port) = AsyncStream.makeStream(of: NWEndpoint.Port.self)
        listener.stateUpdateHandler = { if case .ready = $0, let value = listener.port { port.yield(value) } }
        listener.start(queue: .global())
        defer { listener.cancel() }
        let target = try #require(await ports.first { _ in true })
        let caller = SocketChannel(NWConnection(host: "127.0.0.1", port: target, using: .tcp))
        return (caller, SocketChannel(try #require(await connections.first { _ in true })))
    }

    private static func streams(room: Int = 4096) -> (StreamChannel, StreamChannel) {
        var (inputA, outputB, inputB, outputA): (InputStream?, OutputStream?, InputStream?, OutputStream?)
        Stream.getBoundStreams(withBufferSize: room, inputStream: &inputA, outputStream: &outputB)
        Stream.getBoundStreams(withBufferSize: room, inputStream: &inputB, outputStream: &outputA)
        return (StreamChannel(inputA!, outputA!, way: .bluetooth, patience: 1), StreamChannel(inputB!, outputB!, way: .bluetooth, patience: 1))
    }

    private static func noise(_ count: Int) -> Data {
        var dice = Dice(count)
        return Data((0..<count).map { _ in UInt8(truncatingIfNeeded: dice.next()) })
    }

    /// Opening a socket-backed stream (such as a CoreBluetooth L2CAP channel) initializes CFNetwork's
    /// internal loader thread at default QoS and waits for it synchronously. The stream loop must stay
    /// at default QoS so opening streams does not invert priority, and work queued before the loop
    /// starts must run in order and release its captures once drained.
    @Test func streamsRunAtDefaultQoSAndWorkOverSockets() async throws {
        final class Token: Sendable {}

        let loop = StreamLoop()
        defer { loop.stop() }
        let order = OSAllocatedUnfairLock(initialState: [Int]())
        weak var weakToken: Token?
        do {
            let token = Token()
            weakToken = token
            loop.perform {
                _ = token
                order.withLock { $0.append(0) }
            }
        }
        for index in 1..<20 {
            loop.perform { order.withLock { $0.append(index) } }
        }
        let info = await withCheckedContinuation { (continuation: CheckedContinuation<(name: String?, qos: QualityOfService, rawQoS: qos_class_t), Never>) in
            loop.perform {
                continuation.resume(returning: (Thread.current.name, Thread.current.qualityOfService, qos_class_self()))
            }
        }
        #expect(info.name == "deck.streams")
        #expect(info.qos == .default)
        #expect(info.rawQoS == QOS_CLASS_DEFAULT)
        #expect(order.withLock { $0 } == Array(0..<20))
        // A second turn runs via CFRunLoopPerformBlock, strictly after the startup drain scope exits.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            loop.perform { continuation.resume() }
        }
        #expect(weakToken == nil)

        var fds: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        let (fd0, fd1) = (fds[0], fds[1])
        @Sendable func channel(for fd: Int32) throws -> StreamChannel {
            var readStream: Unmanaged<CFReadStream>?
            var writeStream: Unmanaged<CFWriteStream>?
            CFStreamCreatePairWithSocket(nil, fd, &readStream, &writeStream)
            let maybeRead = readStream?.takeRetainedValue()
            let maybeWrite = writeStream?.takeRetainedValue()
            guard let read = maybeRead, let write = maybeWrite else {
                Darwin.close(fd)
                throw ChannelError.closed
            }
            CFReadStreamSetProperty(read, CFStreamPropertyKey(kCFStreamPropertyShouldCloseNativeSocket), kCFBooleanTrue)
            return StreamChannel(read as InputStream, write as OutputStream, way: .bluetooth, patience: 1)
        }
        let (a, b) = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(StreamChannel, StreamChannel), any Error>) in
            DispatchQueue(label: "deck.test.bluetooth", qos: .userInitiated).async {
                do {
                    let first: StreamChannel
                    do {
                        first = try channel(for: fd0)
                    } catch {
                        Darwin.close(fd1)
                        throw error
                    }
                    do {
                        let second = try channel(for: fd1)
                        continuation.resume(returning: (first, second))
                    } catch {
                        first.close()
                        throw error
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        defer {
            a.close()
            b.close()
        }
        let payload = Self.noise(64 * 1024)
        for (from, to) in [(a, b), (b, a)] {
            async let sent: Void = from.write(payload)
            let received = try await to.read(payload.count)
            try await sent
            #expect(received == payload)
        }
        a.close()
        b.close()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            StreamLoop.shared.perform { continuation.resume() }
        }
    }

    @Test func streamsCarryBytesInBothDirections() async throws {
        let (a, b) = Self.streams()
        let data = Self.noise(300_000)
        for (from, to) in [(a, b), (b, a)] {
            async let sent: Void = from.write(data)
            var received = Data()
            for count in [1, 2, 4096, 4097, 100_000] { received += try await to.read(count) }
            received += try await to.read(data.count - received.count)
            try await sent
            #expect(received == data)
        }
        a.close()
        await #expect(throws: (any Error).self) { try await a.read(1) }
        await #expect(throws: (any Error).self) { try await b.read(1) }
    }

    /// The other side takes nothing: the app there is suspended. The sender neither waits for ever nor
    /// collects what it wants to send.
    @Test func aChannelThatIsStuckEnds() async throws {
        let (a, _) = Self.streams()
        let start = ContinuousClock.now
        await #expect(throws: (any Error).self) { try await a.write(Self.noise(50_000)) }
        #expect(ContinuousClock.now - start < .seconds(4))
        await #expect(throws: (any Error).self) { try await a.write(Data([1])) }

        let (b, c) = Self.streams()
        let reading = Task { try await b.read(10) }
        try await Task.sleep(for: .milliseconds(20))
        b.close()
        await #expect(throws: (any Error).self) { try await reading.value }
        c.close()
    }

    @Test func aSessionWorksOverStreams() async throws {
        let key = VaultKey()
        let (a, b) = Self.streams()
        let (caller, host) = (NearbyConnection(a, profile: .quick), NearbyConnection(b, profile: .quick))
        async let open = caller.open(as: .caller(key))
        #expect(try await host.open(as: .host([key])).key == key)
        _ = try await open
        #expect(await caller.transcript == host.transcript)
        // The first message is a short one, or the other side takes it for a stranger.
        try await caller.post(.refusal)
        guard case .refusal = try await host.next() else { throw ChannelError.closed }
        await caller.setSource { nil }
        try await caller.post(.blob(number: 1, Self.noise(100_000)))
        try await caller.post(.thanks)
        // Once the exchange has begun, the short message overtakes the long one.
        guard case .thanks = try await host.next() else { throw ChannelError.closed }
        guard case .blob(1, let data) = try await host.next() else { throw ChannelError.closed }
        #expect(data == Self.noise(100_000))
        await caller.close()
        await #expect(throws: (any Error).self) { try await host.next() }
    }

    /// However much there is to send, a slow connection has one message of it in memory.
    @Test func aSlowConnectionTakesOneLongMessageAtATime() async throws {
        actor Count {
            private(set) var asked = 0
            func next() -> (NearbyMessage, Outbox.Lane)? {
                asked += 1
                return (.blob(number: UInt64(asked), Data(count: 10)), .bulk)
            }
        }
        let key = VaultKey()
        let (a, b) = Pipe.pair(.bluetooth, room: 1)
        let (caller, host) = (NearbyConnection(a, profile: .quick), NearbyConnection(b, profile: .quick))
        async let open = caller.open(as: .caller(key))
        _ = try await (host.open(as: .host([key])), open)
        let count = Count()
        await caller.setSource { await count.next() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await count.asked <= 3)
        for number in 1...100 {
            guard case .blob(UInt64(number), _) = try await host.next() else { throw ChannelError.closed }
        }
        #expect(await count.asked <= 103)
        await caller.close()
    }

    /// Until the exchange begins, the other side waits for one message after the other. A short message does not
    /// overtake a long one before it, also when both wait to be sent.
    @Test(arguments: [NearbyWay.network, .bluetooth]) func theBeginningKeepsItsOrder(way: NearbyWay) async throws {
        let key = VaultKey()
        // The other side reads nothing for now, so everything after the first frame waits.
        let (a, b) = Pipe.pair(way, room: 1)
        let (caller, host) = (NearbyConnection(a, profile: .quick), NearbyConnection(b, profile: .quick))
        async let open = caller.open(as: .caller(key))
        _ = try await (host.open(as: .host([key])), open)
        // The long one is as long as an identity with the keys of the apps: one frame of the network.
        let messages: [NearbyMessage] = [.refusal, .met(generation: 1), .blob(number: 1, Self.noise(57_000)), .thanks]
        for message in messages { try await caller.post(message) }
        for message in messages { #expect(try await host.next().encoded() == message.encoded()) }
        await caller.close()
    }

    @Test func framesArePutTogetherInTheRightLane() throws {
        var dice = Dice(5)
        var count = 0
        for _ in 0..<200 {
            var outbox = Outbox(frameSize: 1 + dice.roll(50))
            var inbox = Outbox.Inbox()
            var sent: [Outbox.Lane: [Data]] = [:]
            var received: [Data] = []
            for _ in 0..<(1 + dice.roll(20)) {
                let message = Data("\(count) ".utf8) + Self.noise(1 + dice.roll(200))
                count += 1
                let lane = Outbox.Lane.allCases[dice.roll(3)]
                outbox.append(message, lane)
                sent[lane, default: []].append(message)
                if dice.chance(50), let frame = outbox.next(), let message = try inbox.take(frame, limit: 1000) { received.append(message) }
            }
            while let frame = outbox.next() { if let message = try inbox.take(frame, limit: 1000) { received.append(message) } }
            #expect(outbox.size == 0)
            #expect(received.count == sent.values.joined().count && Set(received) == Set(sent.values.joined()))
            for messages in sent.values { #expect(received.filter(Set(messages).contains) == messages) }
        }
        var inbox = Outbox.Inbox()
        #expect(throws: WireError.malformed) { try inbox.take(Data(count: 12), limit: 10) }
        #expect(throws: WireError.malformed) { try inbox.take(Data([7]), limit: 10) }
        #expect(throws: WireError.malformed) { try inbox.take(Data(), limit: 10) }
    }

    @Test func nearbyReceiptsShareAFrameAndAnIsolatedOneNeverWaitsForAnother() async throws {
        let (a, b) = Pipe.pair()
        let caller = NearbyConnection(a, profile: .quick, isCaller: true)
        let host = NearbyConnection(b, profile: .quick)
        let key = VaultKey()
        async let open = caller.open(as: .caller(key))
        _ = try await host.open(as: .host([key]))
        _ = try await open
        let before = a.written
        func burst(on connection: isolated NearbyConnection) throws {
            for i in 1...8 { try connection.post(.stored([UInt64(i)])) }
        }
        try await burst(on: caller)
        guard case .stored(let batch, nil) = try await host.next() else { throw ChannelError.closed }
        #expect(batch == (1...8).map(UInt64.init))
        let bytes = a.written - before
        for i in 1...8 {
            try await caller.post(.stored([UInt64(i)]))
            guard case .stored(let single, nil) = try await host.next() else { throw ChannelError.closed }
            #expect(single == [UInt64(i)])
        }
        let separate = a.written - before - bytes
        #expect(bytes * 2 < separate, "batch \(bytes) bytes, separate \(separate)")
        await caller.close()
        await host.close()
    }

    @Test func aReceiptFitsInTheReturningCheckpoint() async throws {
        let (a, b) = Pipe.pair()
        let caller = NearbyConnection(a, profile: .quick, isCaller: true)
        let host = NearbyConnection(b, profile: .quick)
        let key = VaultKey()
        async let open = caller.open(as: .caller(key))
        _ = try await host.open(as: .host([key]))
        _ = try await open
        let place = Replica.Place(run: 7, last: 10, upTo: 4)
        let before = a.written
        try await caller.post(.documents([], place: place))
        _ = try await host.next()
        let bytes = a.written - before
        func respond(_ connection: isolated NearbyConnection) throws {
            try connection.post(.stored([13]))
            guard let reply = connection.returning(.documents([], place: place)) else { throw ChannelError.closed }
            try connection.post(reply)
        }
        try await respond(caller)
        let message = try await host.next()
        #expect(a.written - before == bytes * 2)
        guard case .stored(let versions, let checkpoint) = message else { throw ChannelError.closed }
        #expect(versions == [13] && checkpoint == place)
        await caller.close()
        await host.close()
    }

    @Test(arguments: [false, true], [
        Replica.Place(run: 7, last: 10, upTo: 5),
        Replica.Place(run: 7, last: 10, upTo: 3),
        Replica.Place(run: 8, last: 10, upTo: 5)
    ])
    func aBurstRetiresOnlyACheckpointCoveredByTheNextPage(hasCopy: Bool, next: Replica.Place) async throws {
        let (a, b) = Pipe.pair()
        let caller = NearbyConnection(a, profile: .quick, isCaller: true)
        let host = NearbyConnection(b, profile: .quick)
        let key = VaultKey()
        async let open = caller.open(as: .caller(key))
        _ = try await host.open(as: .host([key]))
        _ = try await open
        let earlier = Replica.Place(run: 7, last: 10, upTo: 4)
        let covers = next == Replica.Place(run: 7, last: 10, upTo: 5)
        func burst(on link: isolated NearbyConnection) throws {
            let now = ContinuousClock.now
            try link.post(.stored([1]))
            guard case .stored([1], earlier) = link.returning(.documents([], place: earlier), at: now) else { throw ChannelError.closed }
            try link.post(.stored([2]))
            try #require(link.returning(.documents([], place: earlier), at: now) == nil)
            try link.post(.stored([3]))
            let page = link.returning(.documents(hasCopy ? [(DocumentKey(.clip, "a"), Document())] : [], place: next), at: now)
            if hasCopy || !covers {
                guard case .documents(let entries, next) = page else { throw ChannelError.closed }
                #expect(entries.count == (hasCopy ? 1 : 0))
            } else {
                #expect(page == nil)
            }
        }
        try await burst(on: caller)
        guard case .stored(let versions, let checkpoint) = try await host.next() else { throw ChannelError.closed }
        #expect(versions == [2, 3])
        #expect(checkpoint == (covers ? (hasCopy ? nil : next) : earlier))
        await caller.close()
        await host.close()
    }

    @Test func originalRangesAreBoundedAndUnambiguous() throws {
        let blob = Replica.Blob(id: "a", stamp: Stamp(time: 1, device: 2))
        for invalid in [0..<0, (-1)..<2, 0..<(CloudBlobs.sizeLimit + 1)] {
            #expect(throws: WireError.self) { _ = try NearbyMessage.askForBlob(number: 0, blob, invalid).encoded() }
        }
        let encoded = try NearbyMessage.askForBlob(number: 0, blob, 1..<2).encoded()
        for bounds: [UInt8] in [[1, 1], [2, 1], [1, 2, 0], [1]] {
            #expect(throws: WireError.self) { _ = try NearbyMessage(decoding: encoded.dropLast(2) + Data(bounds)) }
        }
    }

    @Test func receiptsAreBoundedAndUnambiguous() throws {
        for bytes: [UInt8] in [
            [23, 2], [23, 0, 0], [24, 0], [24, 1, 0], [24, 17], [24, 1] + Array(repeating: 0, count: 9),
            [24, 0x80], [24, 0x81] + Array(repeating: 0, count: 8),
        ] {
            #expect(throws: WireError.self) { _ = try NearbyMessage(decoding: Data(bytes)) }
        }
        #expect(throws: WireError.self) { _ = try NearbyMessage.stored(Array(repeating: 0, count: LiveCopies.limit + 1)).encoded() }
        let incomplete = Replica.Place(run: 1, last: 2, upTo: 1)
        #expect(throws: WireError.self) { _ = try NearbyMessage.caughtUp(incomplete).encoded() }
        #expect(throws: WireError.self) { _ = try NearbyMessage(decoding: Data([25]) + incomplete.encoded) }
    }

    @Test func messagesSurviveTheirBytes() throws {
        let clip = DocumentKey(.clip, "a")
        var document = Document()
        document.set(1, to: Data([1]), at: Stamp(time: 5, device: 6))
        let place = Replica.Place(run: .max, last: 10, upTo: 7)
        let card = IdentityCard(keys: [.init(algorithm: 2, publicKey: Data([4, 5])), .init(algorithm: 1, publicKey: Data([6]))])
        let messages: [NearbyMessage] = [
            .hello(device: "mac", run: 7, isResting: true), .seen(number: 3, place: place), .seen(number: 4, place: nil), .offer(number: 1, [1, .max]),
            .want(number: 1, Data([3])), .documents([(clip, document)], place: place), .documents([], place: nil),
            .requestReceipts(true), .requestReceipts(false), .stored([1, .max]), .stored([1, .max], place: place),
            .caughtUp(Replica.Place(run: .max, last: 10, upTo: 10)),
            .received(number: 9),
            .askForBlob(number: 2, .init(id: "a", stamp: Stamp(time: 1, device: 2)), 0..<124),
            .askForBlob(number: 3, .init(id: "a", stamp: Stamp(time: 1, device: 2)), 1_999_999_999..<2_000_000_000), .blob(number: 2, Data([1, 2])), .dropBlob(number: 2),
            .identity(device: "mac", card, signatures: [Data([1]), Data([2, 3])], generation: 4), .askForSuccession(.init(derivation: 1, hash: Data([5]))),
            .succession([.init(old: card, new: card, signatures: [Data([6])])]), .succession([]), .met(generation: 7), .holds(Data([8])), .refresh(Data([9])),
            .refreshed(Data([10])), .join(guest: Data([1])), .key(VaultKey(), generation: 3), .refusal, .thanks,
        ]
        for message in messages {
            let bytes = try message.encoded()
            #expect(try #require(try NearbyMessage(decoding: bytes)).encoded() == bytes)
            for length in 0..<bytes.count where bytes.count < 200 { _ = try? NearbyMessage(decoding: bytes.prefix(length)) }
        }
        let letter = RelayMessage(from: "a", to: "b", sent: Date(timeIntervalSince1970: 5), body: .stop(request: "r"))
        guard case .relay(9, letter) = try NearbyMessage(decoding: NearbyMessage.relay(number: 9, letter).encoded()) else {
            Issue.record("a message changed")
            return
        }
        #expect(try NearbyMessage(decoding: Data([200, 1, 2])) == nil)
        let ask = NearbyMessage.askForBlob(number: 5, .init(id: "b", stamp: Stamp(time: 3, device: 4)), 123_456_789..<987_654_321)
        guard case .askForBlob(5, .init(id: "b", stamp: Stamp(time: 3, device: 4)), 123_456_789..<987_654_321) = try NearbyMessage(decoding: ask.encoded()) else {
            Issue.record("the place of a download changed")
            return
        }
    }

    // MARK: Names

    @Test func namesTellOnlyTheOwner() throws {
        let key = VaultKey()
        let now = Date()
        let mine = NearbyName(key: key, day: NearbyName.day(now))
        let again = try #require(NearbyName(mine.text))
        #expect(again == mine)
        #expect(NearbyName.groups(of: key, around: now).contains(mine.group))
        #expect(!NearbyName.groups(of: VaultKey(), around: now).contains(mine.group))
        #expect(!NearbyName.groups(of: key, around: now.addingTimeInterval(3 * 86_400)).contains(mine.group))
        #expect(NearbyName(key: key, day: NearbyName.day(now)).device != mine.device)
    }

    @Test func ofTwoDevicesOneCalls() {
        let (key, other, code) = (VaultKey(), VaultKey(), VaultKey())
        for _ in 0..<20 {
            let (a, b) = (NearbyNames(Date()), NearbyNames(Date()))
            let plan = FinderPlan(keys: [other, key])
            let calls = a.calls([b.name(for: key)], plan) + b.calls([a.name(for: key)], plan)
            #expect(calls.map(\.key) == [key])
            #expect(a.calls([b.name(for: VaultKey())], plan).isEmpty)
            // Who scanned a code calls, and who shows it does not.
            #expect(a.calls([b.name(for: code)], FinderPlan(scanned: code)).map(\.key) == [code])
            #expect(a.calls([b.name(for: code)], FinderPlan(offered: code)).isEmpty)
        }
        let me = NearbyNames(Date())
        #expect(me.calls([me.name(for: key)], FinderPlan(keys: [key])).isEmpty)
    }

    /// The order in which the names of a device are found does not count. A secret that is refused does not
    /// keep another one or a code from being used.
    @Test func theBestSecretIsUsedAndACodeIsApart() {
        let (best, old, code) = (VaultKey(), VaultKey(), VaultKey())
        for _ in 0..<20 {
            let (a, b) = (NearbyNames(Date()), NearbyNames(Date()))
            let (me, other) = a.device < b.device ? (a, b) : (b, a)
            let names = [old, code, best].map(other.name)
            for order in [names, names.reversed()] {
                let calls = me.calls(order, FinderPlan(keys: [best, old], scanned: code))
                #expect(Set(calls.map(\.key.id)) == [best.id, code.id] && Set(calls.map(\.id)).count == 2)
                #expect(me.calls(order, FinderPlan(keys: [best, old])).map(\.key) == [best])
                // The one with the larger name only calls with the code.
                #expect(other.calls([old, code, best].map(me.name), FinderPlan(keys: [best, old], scanned: code)).map(\.key) == [code])
            }
        }
    }

    // MARK: Time

    @Test(.measurement) func documentsArriveWithinMilliseconds() async throws {
        let key = VaultKey()
        for (name, ends) in [("TCP", try await Self.sockets() as (any ByteChannel, any ByteChannel)), ("30 KB/s", Pipe.pair(.bluetooth, speed: 30_000))] {
            let (caller, host) = (NearbyConnection(ends.0, profile: .quick), NearbyConnection(ends.1, profile: .quick))
            let start = ContinuousClock.now
            async let open = caller.open(as: .caller(key))
            _ = try await (host.open(as: .host([key])), open)
            try await caller.post(.hello(device: "phone", run: 1, isResting: false))
            _ = try await host.next()
            let opened = ContinuousClock.now - start

            var document = Document()
            document.set(Document.content, to: Self.noise(1000), at: Stamp(time: 1, device: 1))
            var times: [Duration] = []
            for _ in 0..<(name == "TCP" ? 50 : 9) {
                let start = ContinuousClock.now
                try await caller.post(.documents([(DocumentKey(.clip, "a"), document)], place: nil))
                _ = try await host.next()
                times.append(.now - start)
            }
            let median = times.sorted()[times.count / 2]
            print("over \(name): the first message after \(opened), a clip of 1 KB after \(median)")
            #expect(median < (name == "TCP" ? .milliseconds(20) : .milliseconds(150)))
            await caller.close()
        }
    }

    /// The whole agreement with identities, and a connection after it, with the suite of the apps.
    @Test(.measurement) func howLongTheBeginningTakes() async throws {
        struct NoFinder: NearbyFinder { func follow(_ plan: FinderPlan) async {} }
        let key = VaultKey()
        for name in ["TCP", "30 KB/s"] {
            let secrets = (SecretBox(), SecretBox())
            for round in ["first meeting", "resuming", "resuming"] {
                let mac = try Device("mac", 1, paired: key, profile: .real, secrets: secrets.0) { _, _, _ in NoFinder() }
                let phone = try Device("phone", 2, model: .phone, paired: key, profile: .real, secrets: secrets.1) { _, _, _ in NoFinder() }
                try await mac.link.start()
                try await phone.link.start()
                let ends: (any ByteChannel, any ByteChannel) = name == "TCP" ? try await Self.sockets() : Pipe.pair(.bluetooth, speed: 30_000, room: 4096)
                let start = ContinuousClock.now
                Task { await phone.link.serve(ends.0, as: .caller(key)) }
                Task { await mac.link.serve(ends.1, as: nil) }
                #expect(try await eventually(.seconds(30)) { await (mac.link.peers.count, phone.link.peers.count) == (1, 1) })
                print("\(round) over \(name): \(ContinuousClock.now - start)")
                await phone.link.stop()
                await mac.link.stop()
            }
        }
    }

    @Test func tenThousandClipsCatchUp() async throws {
        let key = VaultKey()
        let sockets = try await Self.sockets()
        struct NoFinder: NearbyFinder { func follow(_ plan: FinderPlan) async {} }
        let mac = try Device("mac", 1, paired: key) { _, _, _ in NoFinder() }
        let phone = try Device("phone", 2, model: .phone, paired: key) { _, _, _ in NoFinder() }
        let texts = (0..<10_000).map { "clip \($0) " + Self.noise(250).base64EncodedString() }
        try await mac.copy(texts)
        try await mac.link.start()
        try await phone.link.start()
        func connect(_ a: any ByteChannel, _ b: any ByteChannel) {
            Task { await phone.link.serve(a, as: .caller(key)) }
            Task { await mac.link.serve(b, as: nil) }
        }
        connect(sockets.0, sockets.1)
        #expect(try await eventually(.seconds(60)) { try await phone.replica.seen("mac")?.upTo == 10_000 })
        #expect(try await phone.texts.count == 10_000)
        await phone.link.stop()
        await mac.link.stop()

        // The same two meet over Bluetooth, and the phone does not remember how far it was.
        try await phone.replica.setState("seen.mac", nil)
        try await mac.replica.setState("seen.phone", nil)
        try await mac.link.start()
        try await phone.link.start()
        let slow = Pipe.pair(.bluetooth, speed: 30_000, room: 4096)
        connect(slow.0, slow.1)
        #expect(try await eventually(.seconds(60)) { try await (phone.replica.seen("mac")?.upTo, mac.replica.seen("phone")?.upTo) == (10_000, 10_000) })
        await phone.link.stop()
        await mac.link.stop()
    }

    // MARK: Strangers

    /// Anybody around can connect. Without the key they get no memory, no time and no answer.
    @Test func strangersAreCutOff() async throws {
        struct NoFinder: NearbyFinder { func follow(_ plan: FinderPlan) async {} }
        let key = VaultKey()
        let mac = try Device("mac", 1, paired: key) { _, _, _ in NoFinder() }
        try await mac.link.start()
        func visit(_ bytes: Data) async throws -> (Duration, Int) {
            let (a, b) = Pipe.pair()
            let start = ContinuousClock.now
            let served = Task { await mac.link.serve(b, as: nil) }
            try await a.write(bytes)
            #expect(await served.value == nil)
            return (.now - start, b.written)
        }
        let call = try NearbyHandshake.Caller(key: VaultKey(), profile: .quick).call
        for bytes in [call, Data([1]) + Data(count: 40), Data([NearbyHandshake.version, 255, 255]), Self.noise(2000)] {
            let (time, answer) = try await visit(bytes)
            // At once means before the patience of five seconds, also on a busy machine.
            #expect(time < .seconds(4) && answer == 0)
        }
        // A call that was recorded is answered, and then nothing follows.
        let recorded = try NearbyHandshake.Caller(key: key, profile: .quick).call
        let (time, _) = try await visit(recorded + Data(count: Suite.quick.offerLength))
        #expect(time < .seconds(4))

        // Those who say nothing at all. One of nine has no place, and the others are cut off after a while.
        let silent = (0..<9).map { _ in Pipe.pair() }
        let start = ContinuousClock.now
        let ends = await withTaskGroup(of: Duration.self) { group in
            for pipe in silent {
                group.addTask {
                    _ = await mac.link.serve(pipe.1, as: nil)
                    return .now - start
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(ends.count { $0 < .seconds(3) } == 1)
        #expect(ends.allSatisfy { $0 < .seconds(9) })
        await mac.link.stop()
    }

    /// A small compressed frame that expands past `NearbyConnection.messageLimit` must be rejected by `next()`.
    @Test func compressedFrameExpandingPastMessageLimitIsRejected() async throws {
        let key = VaultKey()
        let (callerPipe, hostPipe) = Pipe.pair(.network)
        let host = NearbyConnection(hostPipe, profile: .quick)
        async let hostOpened = host.open(as: .host([key]))

        let caller = try NearbyHandshake.Caller(key: key, profile: .quick)
        try await callerPipe.write(caller.call)
        let start = try await callerPipe.read(NearbyHandshake.startLength)
        let rest = try await callerPipe.read(NearbyHandshake.length(start))
        guard case .agree(let agreeing) = try caller.take(start + rest) else {
            Issue.record("expected fresh handshake")
            return
        }
        try await callerPipe.write(agreeing.offer)
        let callerOpened = try agreeing.finish(try await callerPipe.read(agreeing.suite.acceptedLength))
        _ = try await hostOpened

        // 9 MiB of zeros compresses under LZFSE to well under one 64 KB frame, but exceeds `messageLimit` (8 MiB).
        let bomb = Data(repeating: 0, count: NearbyConnection.messageLimit + 1024 * 1024)
        let packed = Padding.pack(bomb, compressing: true)
        #expect(packed.count < 64 * 1024)
        var session = callerOpened.session
        let frame = try session.seal(Data([0x80]) + packed)
        let framed = withUnsafeBytes(of: UInt32(frame.count).bigEndian) { Data($0) } + frame
        try await callerPipe.write(framed)

        await #expect(throws: WireError.malformed) {
            _ = try await host.next()
        }
    }
}
