// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Network
import Testing

@testable import DeckSync

struct NearbyTests {
    private func pair(_ key: VaultKey = VaultKey()) -> (NearbySession, NearbySession) {
        let (a, b) = (NearbySession.greeting(), NearbySession.greeting())
        return (
            NearbySession(key: key, mine: a, theirs: b, isCaller: true),
            NearbySession(key: key, mine: b, theirs: a, isCaller: false)
        )
    }

    @Test func framesOpenOnceAndInOrder() throws {
        var (caller, host) = pair()
        let frames = try (0..<3).map { try caller.seal(Data([UInt8($0)])) }
        #expect(throws: (any Error).self) { try host.open(frames[1]) }
        for (index, frame) in frames.enumerated() { #expect(try host.open(frame) == Data([UInt8(index)])) }
        #expect(throws: (any Error).self) { try host.open(frames[2]) }
        #expect(throws: (any Error).self) { try caller.open(frames[0]) }
        #expect(try caller.open(host.seal(Data([9]))) == Data([9]))
    }

    @Test func anotherConnectionOrKeyOpensNothing() throws {
        let key = VaultKey()
        var (first, _) = pair(key)
        var (_, second) = pair(key)
        #expect(throws: (any Error).self) { try second.open(first.seal(Data([1]))) }
    }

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

    /// Two connections over the loopback interface: the real sockets, framing and keys.
    @Test func documentsArriveWithinMilliseconds() async throws {
        let key = VaultKey()
        let listener = try NWListener(using: .tcp)
        let (connections, incoming) = AsyncStream.makeStream(of: NWConnection.self)
        listener.newConnectionHandler = { incoming.yield($0) }
        let (ports, port) = AsyncStream.makeStream(of: NWEndpoint.Port.self)
        listener.stateUpdateHandler = { state in
            if case .ready = state, let value = listener.port { port.yield(value) }
        }
        listener.start(queue: .global())
        defer { listener.cancel() }
        let target = try #require(await ports.first { _ in true })

        let caller = NearbyConnection(NWConnection(host: "127.0.0.1", port: target, using: .tcp), key: key, isCaller: true)
        let (hellos, hello) = AsyncStream.makeStream(of: String.self)
        let call = Task { await caller.run(as: "phone") { if case .hello(let name) = $0 { hello.yield(name) } } }
        let host = NearbyConnection(try #require(await connections.first { _ in true }), key: key, isCaller: false)
        let (arrivals, arrival) = AsyncStream.makeStream(of: ContinuousClock.Instant.self)
        let serve = Task { await host.run(as: "mac") { if case .documents = $0 { arrival.yield(.now) } } }
        #expect(await hellos.first { _ in true } == "mac")

        var document = Document()
        document.set(Document.content, to: Data(repeating: 7, count: 4000), at: Stamp(time: 1, device: 1))
        var times: [Duration] = []
        var iterator = arrivals.makeAsyncIterator()
        for _ in 0..<50 {
            let start = ContinuousClock.now
            await caller.post(.documents([(DocumentKey(.clip, "a"), document)]))
            times.append(try #require(await iterator.next()) - start)
        }
        let median = times.sorted()[25]
        print("nearby, median of 50 over loopback: \(median)")
        #expect(median < .milliseconds(20))
        await caller.cancel()
        await host.cancel()
        await call.value
        await serve.value
    }

    /// Anybody on the network can connect. Without the key they get no memory and no time.
    @Test(.timeLimit(.minutes(1))) func aStrangerIsCutOff() async throws {
        let listener = try NWListener(using: .tcp)
        let (hosts, host) = AsyncStream.makeStream(of: Duration.self)
        listener.newConnectionHandler = { connection in
            Task {
                let start = ContinuousClock.now
                await NearbyConnection(connection, key: VaultKey(), isCaller: false).run(as: "mac") { _ in }
                host.yield(.now - start)
            }
        }
        let (ports, port) = AsyncStream.makeStream(of: NWEndpoint.Port.self)
        listener.stateUpdateHandler = { if case .ready = $0, let value = listener.port { port.yield(value) } }
        listener.start(queue: .global())
        defer { listener.cancel() }
        let target = try #require(await ports.first { _ in true })
        var ends = hosts.makeAsyncIterator()

        let large = NWConnection(host: "127.0.0.1", port: target, using: .tcp)
        large.start(queue: .global())
        large.send(content: NearbySession.greeting() + withUnsafeBytes(of: UInt32(1_000_000).bigEndian) { Data($0) }, completion: .idempotent)
        #expect(try #require(await ends.next()) < .seconds(2))

        let silent = NWConnection(host: "127.0.0.1", port: target, using: .tcp)
        silent.start(queue: .global())
        #expect(try #require(await ends.next()) < .seconds(8))
        large.cancel()
        silent.cancel()
    }
}
