// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import Testing

@testable import DeckSync

struct PairingCodeTests {
    private static let card = IdentityCard(keys: [.init(algorithm: 1, publicKey: Data([1, 2, 3]))])
    private let code = PairingOffer(host: card, lasting: .seconds(300)).code

    @Test func aCodeSurvivesItsText() throws {
        #expect(try PairingCode(code.text) == code)
        #expect(try PairingCode("  \(code.text)\n") == code)
        #expect(code.text.hasPrefix("deck://pair/") && code.text.count == 132)
        #expect(PairingCode.isCode(code.text))
        #expect(PairingOffer(host: Self.card, lasting: .seconds(300)).code != code)
    }

    @Test func anythingElseIsRefused() throws {
        let text = code.text
        let body = text.dropFirst("deck://pair/".count)
        for wrong in ["", "deck://pair/", "https://deckclip.app", "deck://rule/\(body)", String(body), "deck://pair/ä", String(text.dropLast()), text + "AAAA", text + "="] {
            #expect(throws: PairingError.malformed, "\(wrong)") { try PairingCode(wrong) }
        }
        // Every letter counts.
        for index in stride(from: 13, to: text.count, by: 1) {
            var letters = Array(text)
            letters[index] = letters[index] == "A" ? "B" : "A"
            let changed = String(letters)
            #expect(throws: PairingError.self, "\(index)") { try PairingCode(changed) }
        }
    }

    @Test func anExpiredOrNewerCodeSaysSo() throws {
        #expect(throws: PairingError.expired) { try PairingCode(code.text, now: code.expires.addingTimeInterval(301)) }
        // The clock of the guest may be a little ahead.
        #expect(try PairingCode(code.text, now: code.expires.addingTimeInterval(200)) == code)
        #expect(throws: PairingError.newer) { try PairingCode("deck://pair/" + Data([2, 1, 2]).base64EncodedString()) }
    }

    @Test func aCodeNamesOneHost() {
        #expect(code.isFromHost(Self.card))
        #expect(!code.isFromHost(IdentityCard(keys: [.init(algorithm: 1, publicKey: Data([1, 2, 4]))])))
        #expect(!code.isFromHost(IdentityCard(keys: [.init(algorithm: 2, publicKey: Data([1, 2, 3]))])))
        #expect(!code.isFromHost(IdentityCard(keys: Self.card.keys + [.init(algorithm: 2, publicKey: Data([1]))])))
    }

    /// Takes the steps of Spec/Pairing.tla in random order: guests that ask again and again, answers that
    /// get lost, and a thief that has seen the code.
    @Test func atMostOneGuestGetsTheKey() throws {
        for seed in 0..<2000 {
            var dice = Dice(seed)
            let start = ContinuousClock.now
            var offer = PairingOffer(host: Self.card, lasting: .seconds(100), now: start)
            let guests = (0..<3).map { Data(repeating: UInt8($0), count: 16) }
            var given: Set<Int> = []
            var now = start
            for _ in 0..<20 {
                now += .seconds(dice.roll(12))
                let guest = dice.roll(guests.count)
                switch dice.roll(10) {
                case 0: offer.close()
                default:
                    let wasOver = offer.isOver(at: now)
                    let gets = offer.take(guests[guest], device: "\(guest)", at: now)
                    if wasOver { #expect(!gets, "seed \(seed): a code that is over gave the key away") }
                    if !wasOver, given.contains(guest) { #expect(gets, "seed \(seed): a guest cannot ask again") }
                    if gets { given.insert(guest) }
                }
            }
            #expect(given.count <= 1, "seed \(seed)")
        }
    }
}

/// Devices that join over connections in memory.
@Suite(.timeLimit(.minutes(2)))
struct PairingTests {
    @Test func showingCodeWhileDisabledDoesNotReconnectExistingPeers() async throws {
        let room = Room()
        let key = VaultKey()
        let old = try Device("old", 1, in: room, ways: [.network], paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.network], paired: key)
        let guest = try Device("guest", 3, in: room, ways: [.network])
        try await old.link.start()
        try await old.copy(["one"])
        try await phone.link.startForPairing()
        let code = try await phone.link.makeOffer()
        #expect(await room.calls.isEmpty)
        await phone.link.cancelOffer()
        #expect(await room.calls.isEmpty)
        try await guest.link.start()
        let second = try await phone.link.makeOffer()
        #expect(code != second)
        #expect(try await guest.link.join(second) == "phone")
        try #require(try await eventually { await phone.log.joined == ["guest"] })
        try await phone.link.start()
        #expect(try await eventually { try await phone.texts == ["one"] })
        for device in [old, phone, guest] { await device.link.stop() }
    }

    @Test(arguments: [NearbyWay.network, .bluetooth]) func aDeviceJoinsAndSyncs(way: NearbyWay) async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, ways: [way])
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [way])
        try await mac.copy(["a", "b"])
        try await phone.copy(["c"])
        try await mac.link.start()
        try await phone.link.start()
        #expect(try await mac.link.isPaired == false)
        let code = try await mac.link.makeOffer()
        // Showing a code pairs nothing.
        #expect(try await mac.link.isPaired == false)
        #expect(mac.secrets.pairedKey == nil)
        #expect(try await phone.link.join(PairingCode(code.text)) == "mac")
        #expect(try await eventually { try await (mac.texts, phone.texts) == (["a", "b", "c"], ["a", "b", "c"]) })
        #expect(try await eventually { await mac.log.joined == ["phone"] })
        #expect(try await mac.link.isPaired)
        #expect(try await phone.link.isPaired)
        let key = try #require(mac.secrets.pairedKey)
        #expect(phone.secrets.pairedKey == key)
        #expect(key != code.secret)

        // The code is of no use any more.
        let late = try Device("late", 3, in: room, ways: [way])
        try await late.link.start()
        await #expect(throws: PairingError.notFound) { try await late.link.join(code, within: .milliseconds(300)) }

        // A second code brings another device to the same key.
        let second = try await mac.link.makeOffer()
        #expect(try await late.link.join(second) == "mac")
        #expect(try await eventually { try await late.texts == ["a", "b", "c"] })
        #expect(late.secrets.pairedKey == key)
        for device in [mac, phone, late] { await device.link.stop() }
    }

    @Test func onlyOneOfTwoGuestsJoins() async throws {
        for _ in 0..<10 {
            let room = Room()
            let mac = try Device("mac", 1, in: room)
            let guests = try [2, 3, 4].map { try Device("guest \($0)", UInt64($0), in: room) }
            for device in [mac] + guests { try await device.link.start() }
            let code = try await mac.link.makeOffer()
            let results = await withTaskGroup(of: Bool.self) { group in
                // Long enough for a whole agreement on a busy machine; the others wait until then.
                for guest in guests { group.addTask { (try? await guest.link.join(code, within: .seconds(3))) != nil } }
                return await group.reduce(into: 0) { $0 += $1 ? 1 : 0 }
            }
            #expect(results == 1)
            #expect(try guests.count { $0.secrets.pairedKey != nil } == 1)
            for device in [mac] + guests { await device.link.stop() }
        }
    }

    /// The connection ends at every possible point. The guest tries again and gets the key in the end.
    @Test func aGuestThatLostTheAnswerTriesAgain() async throws {
        for cut in stride(from: 1, to: 24, by: 1) {
            let scanned = Scanned()
            let mac = try Device("mac", 1) { _, _, _ in scanned }
            let phone = try Device("phone", 2, model: .phone) { _, _, _ in scanned }
            try await mac.link.start()
            try await phone.link.start()
            let code = try await mac.link.makeOffer()
            let join = Task { try await phone.link.join(code, within: .seconds(5)) }
            try await Task.sleep(for: .milliseconds(5))
            var left = cut
            for _ in 0..<3 where !join.isCancelled {
                let (a, b) = Pipe.pair()
                let end = Cut(a, after: left)
                left = .max
                async let call = phone.link.serve(end, as: .caller(code.secret))
                async let answer = mac.link.serve(b, as: nil)
                _ = await (call, answer)
                if phone.secrets.pairedKey != nil { break }
            }
            #expect(try await join.value == "mac", "cut after \(cut) steps")
            #expect(phone.secrets.pairedKey == mac.secrets.pairedKey, "cut after \(cut) steps")
            await mac.link.stop()
            await phone.link.stop()
        }
    }

    /// Takes the steps of Spec/Pairing.tla with the key of the host. The connection ends at every possible point, and
    /// the guest gives up then. Once the host is paired it stays so, also when the key did not arrive, and it keeps
    /// every key that a guest stored. `theHostIsPairedFromTheNumberOn` checks where being paired begins.
    @Test func theHostIsPairedOnlyByAGuest() async throws {
        var wasPaired = false
        var wasPairedAlone = false
        for cut in stride(from: 1, to: 24, by: 1) {
            let scanned = Scanned()
            let mac = try Device("mac", 1) { _, _, _ in scanned }
            let phone = try Device("phone", 2, model: .phone) { _, _, _ in scanned }
            try await mac.link.start()
            try await phone.link.start()
            let code = try await mac.link.makeOffer()
            #expect(try await !mac.link.isPaired, "cut after \(cut) steps")
            let join = Task { try await phone.link.join(code, within: .seconds(5)) }
            try await Task.sleep(for: .milliseconds(5))
            let (a, b) = Pipe.pair()
            async let call = phone.link.serve(Cut(a, after: cut), as: .caller(code.secret))
            async let answer = mac.link.serve(b, as: nil)
            _ = await (call, answer)
            join.cancel()
            _ = try? await join.value
            let isPaired = try await mac.link.isPaired
            if let key = phone.secrets.pairedKey { #expect(mac.secrets.pairedKey == key, "cut after \(cut) steps") }
            #expect(isPaired == (mac.secrets.pairedKey != nil), "cut after \(cut) steps")
            #expect(isPaired || !wasPaired, "cut after \(cut) steps: paired before, but not now")
            #expect(!isPaired || cut > 1, "cut after \(cut) steps")
            wasPaired = wasPaired || isPaired
            wasPairedAlone = wasPairedAlone || isPaired && phone.secrets.pairedKey == nil
            await mac.link.stop()
            await phone.link.stop()
        }
        #expect(wasPaired)
        // The connection ended while the phone read the key.
        #expect(wasPairedAlone, "a host whose key did not arrive is paired all the same")
    }

    /// The phone has shown who it is and holds back its number. Until the Mac has the number, the Mac is not paired,
    /// and a code that is taken back meanwhile leaves it so: the Mac refuses the phone. Spec/Pairing.tla:
    /// NoPairingByShowing.
    @Test(arguments: [false, true]) func theHostIsPairedFromTheNumberOn(isTakenBack: Bool) async throws {
        let scanned = Scanned()
        // The number is the last but one that the phone writes in a join, before its thanks.
        let writes = try await {
            let mac = try Device("mac", 1) { _, _, _ in scanned }
            let phone = try Device("phone", 2, model: .phone) { _, _, _ in scanned }
            try await mac.link.start()
            try await phone.link.start()
            let code = try await mac.link.makeOffer()
            let join = Task { try await phone.link.join(code, within: .seconds(5)) }
            try await Task.sleep(for: .milliseconds(5))
            let (a, b) = Pipe.pair()
            let counted = Counted(a)
            async let call = phone.link.serve(counted, as: .caller(code.secret))
            async let answer = mac.link.serve(b, as: nil)
            _ = await (call, answer)
            _ = try await join.value
            await mac.link.stop()
            await phone.link.stop()
            return counted.writes
        }()

        let mac = try Device("mac", 1) { _, _, _ in scanned }
        let phone = try Device("phone", 2, model: .phone) { _, _, _ in scanned }
        try await mac.link.start()
        try await phone.link.start()
        let code = try await mac.link.makeOffer()
        let join = Task { try await phone.link.join(code, within: .seconds(5)) }
        try await Task.sleep(for: .milliseconds(5))
        let (a, b) = Pipe.pair()
        let number = Gate(a, after: writes - 2)
        let host = Waiting(b)
        async let call = phone.link.serve(number, as: .caller(code.secret))
        async let answer = mac.link.serve(host, as: nil)
        // The Mac has read everything that the phone wrote, and waits for more.
        #expect(try await eventually { number.isHolding && host.waits(after: a.written) })
        #expect(try await !mac.link.isPaired)
        #expect(mac.secrets.pairedKey == nil)
        if isTakenBack { await mac.link.cancelOffer() }
        number.open()
        _ = await (call, answer)
        if isTakenBack {
            await #expect(throws: PairingError.used) { try await join.value }
            #expect(try await !mac.link.isPaired)
            #expect(phone.secrets.pairedKey == nil)
        } else {
            #expect(try await join.value == "mac")
            #expect(try await mac.link.isPaired)
            #expect(phone.secrets.pairedKey == mac.secrets.pairedKey)
        }
        await mac.link.stop()
        await phone.link.stop()
    }

    /// Says when a read waits for bytes that the other end has not written yet.
    private final class Waiting: ByteChannel, @unchecked Sendable {
        let way = NearbyWay.network
        private let pipe: Pipe
        private let lock = NSLock()
        private var count = 0
        private var isReading = false

        init(_ pipe: Pipe) { self.pipe = pipe }

        /// Whether all of the bytes that the other end has written were read, and another read waits.
        func waits(after written: Int) -> Bool { lock.withLock { isReading && count == written } }

        func read(_ count: Int) async throws -> Data {
            lock.withLock { isReading = true }
            do {
                let data = try await pipe.read(count)
                lock.withLock { (self.count, isReading) = (self.count + data.count, false) }
                return data
            } catch {
                lock.withLock { isReading = false }
                throw error
            }
        }

        func write(_ data: Data) async throws { try await pipe.write(data) }

        func close() { pipe.close() }
    }

    private struct Scanned: NearbyFinder { func follow(_ plan: FinderPlan) async {} }

    /// Ends after so many reads and writes.
    private final class Cut: ByteChannel, @unchecked Sendable {
        let way = NearbyWay.network
        private let pipe: Pipe
        private let lock = NSLock()
        private var left: Int
        init(_ pipe: Pipe, after steps: Int) { (self.pipe, left) = (pipe, steps) }
        private func step() throws {
            let isOver = lock.withLock {
                left -= 1
                return left < 0
            }
            guard isOver else { return }
            pipe.close()
            throw ChannelError.closed
        }
        func read(_ count: Int) async throws -> Data {
            try step()
            return try await pipe.read(count)
        }
        func write(_ data: Data) async throws {
            try step()
            try await pipe.write(data)
        }
        func close() { pipe.close() }
    }

    /// The person gives up at every possible point while the devices join. Then the phone stores no key and says
    /// no thanks, so that neither device counts the other as joined.
    @Test func aJoinThatWasGivenUpLeavesNothing() async throws {
        for writes in 1... {
            let scanned = Scanned()
            let mac = try Device("mac", 1) { _, _, _ in scanned }
            let phone = try Device("phone", 2, model: .phone) { _, _, _ in scanned }
            try await mac.link.start()
            try await phone.link.start()
            let code = try await mac.link.makeOffer()
            let join = Task { try await phone.link.join(code, within: .seconds(5)) }
            try await Task.sleep(for: .milliseconds(5))
            let (a, b) = Pipe.pair()
            let gate = Gate(b, after: writes)
            async let call = phone.link.serve(a, as: .caller(code.secret))
            async let answer = mac.link.serve(gate, as: nil)
            #expect(try await eventually { if gate.isHolding { true } else { await mac.log.joined == ["phone"] } })
            join.cancel()
            let isJoined = (try? await join.value) != nil
            gate.open()
            _ = await (call, answer)
            #expect(isJoined == !gate.wasHolding, "held after \(writes) writes")
            if !isJoined {
                #expect(phone.secrets.pairedKey == nil, "held after \(writes) writes")
                #expect(await !mac.link.isPaired(with: "phone"), "held after \(writes) writes")
                #expect(await mac.log.joined.isEmpty, "held after \(writes) writes")
            }
            await mac.link.stop()
            await phone.link.stop()
            if !gate.wasHolding { break }
        }
    }

    /// The person gives up and scans another code while the Mac still answers to the first one. What the Mac says
    /// about the first code is not taken for an answer to the second.
    @Test func aJoinThatWasGivenUpLeavesTheNextOneAlone() async throws {
        for writes in 1... {
            let scanned = Scanned()
            let mac = try Device("mac", 1) { _, _, _ in scanned }
            let phone = try Device("phone", 2, model: .phone) { _, _, _ in scanned }
            try await mac.link.start()
            try await phone.link.start()
            let first = try await mac.link.makeOffer()
            let join = Task { try await phone.link.join(first, within: .seconds(5)) }
            try await Task.sleep(for: .milliseconds(5))
            let (a, b) = Pipe.pair()
            let gate = Gate(a, after: writes)
            async let call = phone.link.serve(gate, as: .caller(first.secret))
            async let answer = mac.link.serve(b, as: nil)
            #expect(try await eventually { if gate.isHolding { true } else { await mac.log.joined == ["phone"] } })
            join.cancel()
            let second = try await mac.link.makeOffer()
            let next = Task { try await phone.link.join(second, within: .milliseconds(300)) }
            try await Task.sleep(for: .milliseconds(5))
            gate.open()
            _ = await (call, answer)
            await #expect(throws: PairingError.notFound, "held after \(writes) writes") { try await next.value }
            _ = try? await join.value
            await mac.link.stop()
            await phone.link.stop()
            if !gate.wasHolding { break }
        }
    }

    /// The phone calls over the network and over Bluetooth at once, and the Mac answers both. The first connection
    /// ends after the phone stored the key and before the Mac heard its thanks. The second one gets the key as well
    /// and still thanks the Mac, which then counts the phone as joined. The phone keeps the key that it stored.
    @Test func theSecondConnectionOfAJoinThanksTheHost() async throws {
        let scanned = Scanned()
        // The key is the last that the Mac writes in a join.
        let writes = try await {
            let mac = try Device("mac", 1) { _, _, _ in scanned }
            let phone = try Device("phone", 2, model: .phone) { _, _, _ in scanned }
            try await mac.link.start()
            try await phone.link.start()
            let code = try await mac.link.makeOffer()
            let join = Task { try await phone.link.join(code, within: .seconds(5)) }
            try await Task.sleep(for: .milliseconds(5))
            let (a, b) = Pipe.pair()
            let counted = Counted(b)
            async let call = phone.link.serve(a, as: .caller(code.secret))
            async let answer = mac.link.serve(counted, as: nil)
            _ = await (call, answer)
            _ = try await join.value
            await mac.link.stop()
            await phone.link.stop()
            return counted.writes
        }()

        let mac = try Device("mac", 1) { _, _, _ in scanned }
        let phone = try Device("phone", 2, model: .phone) { _, _, _ in scanned }
        try await mac.link.start()
        try await phone.link.start()
        let code = try await mac.link.makeOffer()
        let join = Task { try await phone.link.join(code, within: .seconds(5)) }
        try await Task.sleep(for: .milliseconds(5))
        let (a, b) = Pipe.pair()
        let late = Gate(b, after: writes - 1)
        async let secondCall = phone.link.serve(a, as: .caller(code.secret))
        async let secondAnswer = mac.link.serve(late, as: nil)
        #expect(try await eventually { late.isHolding })

        let (c, d) = Pipe.pair()
        async let firstCall = phone.link.serve(c, as: .caller(code.secret))
        async let firstAnswer = mac.link.serve(Lost(d) { phone.secrets.pairedKey != nil }, as: nil)
        _ = await (firstCall, firstAnswer)
        #expect(try await join.value == "mac")
        let key = try #require(phone.secrets.pairedKey)
        #expect(await mac.log.joined.isEmpty)

        late.open()
        _ = await (secondCall, secondAnswer)
        #expect(try await eventually { await mac.log.joined == ["phone"] })
        #expect(await mac.link.isPaired(with: "phone"))
        #expect(await phone.link.isPaired(with: "mac"))
        #expect(phone.secrets.pairedKey == key && mac.secrets.pairedKey == key)
        await mac.link.stop()
        await phone.link.stop()
    }

    /// Counts the writes.
    private final class Counted: ByteChannel, @unchecked Sendable {
        let way = NearbyWay.network
        private let pipe: Pipe
        private let lock = NSLock()
        private var count = 0

        init(_ pipe: Pipe) { self.pipe = pipe }

        var writes: Int { lock.withLock { count } }

        func read(_ count: Int) async throws -> Data { try await pipe.read(count) }

        func write(_ data: Data) async throws {
            lock.withLock { count += 1 }
            try await pipe.write(data)
        }

        func close() { pipe.close() }
    }

    /// Ends with the first read that returns after `isOver` became true.
    private final class Lost: ByteChannel, @unchecked Sendable {
        let way = NearbyWay.network
        private let pipe: Pipe
        private let isOver: @Sendable () -> Bool

        init(_ pipe: Pipe, isOver: @escaping @Sendable () -> Bool) { (self.pipe, self.isOver) = (pipe, isOver) }

        func read(_ count: Int) async throws -> Data {
            let data = try await pipe.read(count)
            guard !isOver() else {
                pipe.close()
                throw ChannelError.closed
            }
            return data
        }

        func write(_ data: Data) async throws { try await pipe.write(data) }

        func close() { pipe.close() }
    }

    /// Lets so many writes through and holds the next ones until it is opened.
    private final class Gate: ByteChannel, @unchecked Sendable {
        let way = NearbyWay.network
        private let pipe: Pipe
        private let lock = NSLock()
        private var left: Int
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var hasHeld = false

        init(_ pipe: Pipe, after writes: Int) { (self.pipe, left) = (pipe, writes) }

        var isHolding: Bool { lock.withLock { !waiting.isEmpty } }
        var wasHolding: Bool { lock.withLock { hasHeld } }

        func open() {
            let waiting = lock.withLock {
                isOpen = true
                defer { self.waiting = [] }
                return self.waiting
            }
            for one in waiting { one.resume() }
        }

        func read(_ count: Int) async throws -> Data { try await pipe.read(count) }

        func write(_ data: Data) async throws {
            await withCheckedContinuation { continuation in
                let isHeld = lock.withLock {
                    left -= 1
                    guard left < 0, !isOpen else { return false }
                    hasHeld = true
                    waiting.append(continuation)
                    return true
                }
                if !isHeld { continuation.resume() }
            }
            try await pipe.write(data)
        }

        func close() {
            pipe.close()
            open()
        }
    }

    /// Somebody has photographed the code and answers the phone before the Mac does. The phone says
    /// nothing to them, not even its number, and gets the key of the Mac or none.
    @Test func whoOnlySawTheCodeIsNotTakenForTheHost() async throws {
        let scanned = Scanned()
        let mac = try Device("mac", 1) { _, _, _ in scanned }
        let phone = try Device("phone", 2, model: .phone) { _, _, _ in scanned }
        try await mac.link.start()
        try await phone.link.start()
        let code = try await mac.link.makeOffer()
        let join = Task { try await phone.link.join(code, within: .seconds(5)) }
        try await Task.sleep(for: .milliseconds(5))

        // The thief knows the code and has keys of its own.
        do {
            let thief = try DeviceIdentity([MadeUpScheme()])
            let (a, b) = Pipe.pair()
            let host = NearbyConnection(b, profile: .quick)
            async let call = phone.link.serve(a, as: .caller(code.secret))
            let opened = try await host.open(as: .host([code.secret]))
            try await host.post(.identity(device: "mac", thief.card, signatures: thief.signatures(for: opened, "mac", thief.card), generation: 0))
            await #expect(throws: (any Error).self) { try await host.next() }
            #expect(await call == nil)
        }
        // The thief passes on what the Mac said to it. It was said about another connection.
        do {
            let (toMac, fromMac) = Pipe.pair()
            let guest = NearbyConnection(toMac, profile: .quick)
            async let answer = mac.link.serve(fromMac, as: nil)
            _ = try await guest.open(as: .caller(code.secret))
            let message = try await guest.next()
            guard case .identity = message else { throw ChannelError.closed }
            let (a, b) = Pipe.pair()
            let host = NearbyConnection(b, profile: .quick)
            async let call = phone.link.serve(a, as: .caller(code.secret))
            _ = try await host.open(as: .host([code.secret]))
            try await host.post(message)
            await #expect(throws: (any Error).self) { try await host.next() }
            await guest.close()
            _ = await (answer, call)
        }
        #expect(phone.secrets.pairedKey == nil)

        // The thief takes the key for itself. Then the phone is told that the code was used.
        let (toMac, fromMac) = Pipe.pair()
        let guest = NearbyConnection(toMac, profile: .quick)
        let thief = try DeviceIdentity([MadeUpScheme()])
        async let answer = mac.link.serve(fromMac, as: nil)
        let opened = try await guest.open(as: .caller(code.secret))
        _ = try await guest.next()
        try await guest.post(.identity(device: "thief", thief.card, signatures: thief.signatures(for: opened, "thief", thief.card, .caller), generation: 1))
        try await guest.post(.join(guest: Data(count: 16)))
        guard case .key = try await guest.next() else { throw ChannelError.closed }
        let (a, b) = Pipe.pair()
        async let call = phone.link.serve(a, as: .caller(code.secret))
        async let second = mac.link.serve(b, as: nil)
        await #expect(throws: PairingError.used) { try await join.value }
        await guest.close()
        _ = await (answer, call, second)
        await mac.link.stop()
        await phone.link.stop()
    }

    @Test func anOfferEndsInTimeAndWhenItIsTakenBack() async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room)
        let phone = try Device("phone", 2, in: room, model: .phone)
        try await mac.link.start()
        try await phone.link.start()
        let short = try await mac.link.makeOffer(lasting: .milliseconds(50))
        try await Task.sleep(for: .milliseconds(100))
        await #expect(throws: PairingError.notFound) { try await phone.link.join(short, within: .milliseconds(200)) }
        let taken = try await mac.link.makeOffer()
        await mac.link.cancelOffer()
        await #expect(throws: PairingError.notFound) { try await phone.link.join(taken, within: .milliseconds(200)) }
        // Only the last one counts.
        let old = try await mac.link.makeOffer()
        let new = try await mac.link.makeOffer()
        await #expect(throws: PairingError.notFound) { try await phone.link.join(old, within: .milliseconds(200)) }
        #expect(try await phone.link.join(new) == "mac")
        for device in [mac, phone] { await device.link.stop() }
    }

    /// Either side can end it. The other one finds nobody under the old key any more.
    @Test(arguments: [true, false]) func beingPairedEnds(isMac: Bool) async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room)
        let phone = try Device("phone", 2, in: room, model: .phone)
        try await mac.link.start()
        try await phone.link.start()
        _ = try await phone.link.join(mac.link.makeOffer())
        #expect(try await eventually { await mac.log.peers["phone"] != nil })
        let old = mac.secrets.pairedKey
        try await (isMac ? mac : phone).link.forgetPairing()
        #expect(try (isMac ? mac : phone).secrets.pairedKey == nil)
        #expect(try await eventually { await (mac.log.peers, phone.log.peers) == ([:], [:]) })
        try await Task.sleep(for: .milliseconds(100))
        #expect(await (mac.log.peers, phone.log.peers) == ([:], [:]))
        // Joining again brings them together.
        _ = try await phone.link.join(mac.link.makeOffer())
        #expect(try await eventually { await mac.log.peers["phone"] != nil })
        #expect(try (mac.secrets.pairedKey != old) == isMac)
        for device in [mac, phone] { await device.link.stop() }
    }

    /// Two devices that know each other join again with a code. With the keys of the apps the guest says who it
    /// is in more than a host takes from somebody who has not shown the secret yet.
    @Test func devicesThatHaveMetJoinAgain() async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, ways: [.network], profile: .real)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.network], profile: .real)
        try await mac.link.start()
        try await phone.link.start()
        #expect(try await phone.link.join(mac.link.makeOffer()) == "mac")
        #expect(try await eventually(.seconds(30)) { await phone.log.peers["mac"] != nil })
        #expect(try await phone.link.join(mac.link.makeOffer(), within: .seconds(30)) == "mac")
        #expect(try await eventually { await mac.log.joined == ["phone", "phone"] })
        for device in [mac, phone] { await device.link.stop() }
    }

    /// With the keys of the apps the guest says who it is in many frames of Bluetooth, and then its number in
    /// one. The host hears them in that order.
    @Test func aPhoneJoinsOverBluetoothWithTheKeysOfTheApps() async throws {
        let room = Room()
        let mac = try Device("mac", 1, in: room, ways: [.bluetooth], profile: .real)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.bluetooth], profile: .real)
        try await mac.link.start()
        try await phone.link.start()
        #expect(try await phone.link.join(mac.link.makeOffer(), within: .seconds(30)) == "mac")
        #expect(try await eventually(.seconds(30)) { await phone.log.peers["mac"] == .bluetooth })
        for device in [mac, phone] { await device.link.stop() }
    }

    /// Adding a third device from an already-paired host keeps the existing group; joining a host with a
    /// different key replaces the local pairing and drops the earlier nearby-only peer.
    @Test func threeDeviceGroupPreservesOrReplacesPairingKey() async throws {
        let room = Room()
        let macA = try Device("mac-a", 1, in: room)
        let macB = try Device("mac-b", 2, in: room)
        let macC = try Device("mac-c", 3, in: room)
        let macD = try Device("mac-d", 4, in: room)
        for device in [macA, macB, macC, macD] { try await device.link.start() }

        #expect(try !NearbyLink.hasPairing(in: macA.secrets))
        #expect(try await macB.link.join(macA.link.makeOffer()) == "mac-a")
        #expect(try NearbyLink.hasPairing(in: macA.secrets))
        #expect(try NearbyLink.hasPairing(in: macB.secrets))
        #expect(try await eventually { await macA.log.peers["mac-b"] != nil })
        let groupAB = try #require(macA.secrets.pairedKey)

        // Showing a code on an already-paired device adds a third device without replacing the shared key.
        #expect(try await macC.link.join(macA.link.makeOffer()) == "mac-a")
        #expect(macC.secrets.pairedKey == groupAB)
        try await macC.copy(["from-c"])
        #expect(try await eventually { try await macB.texts.contains("from-c") })

        // Joining a host that holds a different pairing key replaces macA's key and disconnects macB and macC.
        #expect(try await macA.link.join(macD.link.makeOffer()) == "mac-d")
        let groupAD = try #require(macD.secrets.pairedKey)
        #expect(groupAD != groupAB)
        #expect(macA.secrets.pairedKey == groupAD)
        #expect(try await eventually {
            let peers = await macA.log.peers
            return peers["mac-d"] != nil && peers["mac-b"] == nil && peers["mac-c"] == nil
        })
        for device in [macA, macB, macC, macD] { await device.link.stop() }
    }

    /// Cancelling one join must not cancel a newer join that starts right after it.
    @Test func cancellingAJoinDoesNotCancelANewerJoin() async throws {
        let room = Room()
        let host = try Device("host", 1, in: room)
        let guest = try Device("guest", 2, in: room)
        try await host.link.start()
        try await guest.link.start()
        let unreachable = PairingOffer(host: IdentityCard(keys: [.init(algorithm: 1, publicKey: Data([9, 9, 9]))]), lasting: .seconds(60)).code

        for _ in 0..<8 {
            let first = Task { try await guest.link.join(unreachable, within: .seconds(10)) }
            try await Task.sleep(for: .milliseconds(5))
            first.cancel()
            let offer = try await host.link.makeOffer()
            #expect(try await guest.link.join(offer, within: .seconds(10)) == "host")
            _ = await first.result
        }
        for device in [host, guest] { await device.link.stop() }
    }
}

extension DeviceIdentity {
    /// What `NearbyLink` signs.
    func signatures(for opened: NearbyHandshake.Opened, _ device: String, _ card: IdentityCard, _ purpose: IdentityPurpose = .host) throws -> [Data] {
        try sign(NearbyLink.statement(opened, device, card), for: purpose, opened.suite.signatures)
    }
}
