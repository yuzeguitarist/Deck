// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

/// Takes the steps of Spec/Direct.tla in random order on the real code and checks the same
/// properties: connections that begin and end at any point, and files that are replaced by an older
/// copy or by a new one.
struct DirectTests {
    private struct Line: Hashable { let from: Int, to: Int }

    private final class World {
        let folder = FileManager.default.temporaryDirectory.appending(path: "deck-direct-\(UUID().uuidString)")
        var replicas: [Replica] = []
        var files: [URL] = []
        var copies: [URL?]
        var exchanges: [Line: Exchange] = [:]
        var wires: [Line: [NearbyMessage]] = [:]
        private var fileCount = 0
        /// Small enough that a few documents need several steps.
        let limits = Exchange.Limits(
            message: 60, document: .max, blob: 0, part: 1, pageCount: 4, pageSize: 1000, unaskedCount: 1, unaskedSize: 1000, longBacklog: 5, newestCount: 2)

        init(devices: Int) throws {
            copies = Array(repeating: nil, count: devices)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for device in 0..<devices {
                files.append(newFile())
                replicas.append(try open(device))
            }
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        private func newFile() -> URL {
            fileCount += 1
            return folder.appending(path: "\(fileCount).sqlite")
        }

        private func open(_ device: Int) throws -> Replica { try Replica(path: files[device].path, device: UInt64(device + 1)) }

        func name(_ device: Int) -> String { "device \(device)" }

        func edit(_ device: Int, _ key: DocumentKey, _ action: Int, _ step: Int) async throws {
            try await replicas[device].edit(at: Date(timeIntervalSince1970: 1_000_000_000 + Double(step))) { editor in
                switch action {
                case 0...2: try editor.set(key, Document.content, to: Data("\(step)".utf8), again: true)
                case 3: if try editor.document(key).isAlive { try editor.set(key, 2, to: Data("title \(step)".utf8)) }
                default: try editor.delete(key)
                }
            }
        }

        func connect(_ a: Int, _ b: Int) async throws {
            guard exchanges[Line(from: a, to: b)] == nil else { return }
            for (from, to) in [(a, b), (b, a)] {
                let exchange = Exchange(
                    replicas[from], with: name(to), over: NearbyConnection(Pipe.pair().0, profile: .quick), limits: limits, original: { _ in nil })
                exchanges[Line(from: from, to: to)] = exchange
                wires[Line(from: from, to: to)] = []
                try await exchange.begin(after: replicas[to].seen(name(from)))
            }
        }

        func disconnect(_ a: Int, _ b: Int) {
            for line in [Line(from: a, to: b), Line(from: b, to: a)] { (exchanges[line], wires[line]) = (nil, nil) }
        }

        /// Returns whether there was something to send.
        func send(_ line: Line) async throws -> Bool {
            guard let exchange = exchanges[line], (wires[line]?.count ?? 0) < 3, let (message, _) = await exchange.next() else { return false }
            wires[line]?.append(try #require(try NearbyMessage(decoding: message.encoded())))
            return true
        }

        func deliver(_ line: Line) async throws -> Bool {
            guard let message = wires[line]?.first else { return false }
            wires[line]?.removeFirst()
            let back = Line(from: line.to, to: line.from)
            let receiver = try #require(exchanges[back])
            switch message {
            case .offer(let number, let digests): wires[back]?.append(.want(number: number, try await receiver.missing(digests)))
            case .want(let number, let bits): await receiver.want(number, bits)
            case .documents(let documents, let place): _ = try await receiver.receive(documents, place: place)
            default: Issue.record("unexpected message")
            }
            return true
        }

        func backup(_ device: Int) async throws {
            let copy = newFile()
            try await replicas[device].read { try $0.execute("VACUUM INTO '\(copy.path)'") }
            copies[device] = copy
        }

        /// Without a copy the file is a new one.
        func restore(_ device: Int) async throws {
            for other in replicas.indices where other != device { disconnect(device, other) }
            files[device] = newFile()
            if let copy = copies[device] { try FileManager.default.copyItem(at: copy, to: files[device]) }
            replicas[device] = try open(device)
        }

        func everything(_ device: Int, through end: Int = .max) async throws -> [DocumentKey: Document] {
            let news = try await replicas[device].news(after: 0, through: end, limit: 10_000, size: .max)
            return Dictionary(uniqueKeysWithValues: news.entries.map { ($0.key, $0.document) })
        }

        /// A device has everything up to the place that the other one would go on from.
        func expectThatSeenMeansHas(_ context: String) async throws {
            for line in lines {
                let place = try await replicas[line.to].seen(name(line.from))
                let seen = try await everything(line.from, through: replicas[line.from].resume(place))
                let known = try await everything(line.to)
                for (key, document) in seen where !document.isIncluded(in: known[key] ?? Document()) {
                    Issue.record("\(context): \(line.to) would miss \(key.id) of \(line.from)")
                }
            }
        }

        var lines: [Line] { replicas.indices.flatMap { a in replicas.indices.filter { $0 != a }.map { Line(from: a, to: $0) } } }

        /// Goes on until nobody has anything to send. Returns the number of steps.
        func settle() async throws -> Int {
            var steps = 0
            for line in lines where line.from < line.to { try await connect(line.from, line.to) }
            var isBusy = true
            while isBusy, steps < 20_000 {
                isBusy = false
                for line in lines {
                    let (sent, delivered) = (try await send(line), try await deliver(line))
                    if sent || delivered { (isBusy, steps) = (true, steps + 1) }
                }
            }
            return steps
        }
    }

    @Test(arguments: [false, true]) func nothingIsMissedAndNothingGoesRoundInCircles(restores: Bool) async throws {
        for seed in 0..<60 {
            var dice = Dice(seed)
            let devices = 2 + dice.roll(2)
            let world = try World(devices: devices)
            let keys = (0..<8).map { DocumentKey(.clip, "clip \($0)") }
            for step in 1...200 {
                let a = dice.roll(devices)
                let b = (a + 1 + dice.roll(devices - 1)) % devices
                switch dice.roll(100) {
                case 0..<14: try await world.edit(a, keys[dice.roll(keys.count)], dice.roll(5), step)
                case 14..<20: try await world.connect(a, b)
                case 20..<22: world.disconnect(a, b)
                case 22..<24 where restores: try await world.backup(a)
                case 24..<26 where restores: try await world.restore(a)
                case 26..<62: _ = try await world.send(Line(from: a, to: b))
                default: _ = try await world.deliver(Line(from: a, to: b))
                }
                if step.isMultiple(of: 5) { try await world.expectThatSeenMeansHas("seed \(seed), step \(step)") }
            }
            #expect(try await world.settle() < 20_000, "seed \(seed): it never ends")
            let first = try await world.everything(0)
            for device in 1..<devices { #expect(try await world.everything(device) == first, "seed \(seed), device \(device)") }

            // The next connection confirms the prefix exactly once, with no documents.
            for line in world.lines where line.from < line.to {
                world.disconnect(line.from, line.to)
                try await world.connect(line.from, line.to)
            }
            for line in world.lines {
                try #require(try await world.send(line))
                guard case .documents(let entries, let place?) = world.wires[line]?.first else {
                    Issue.record("seed \(seed): \(line) did not confirm")
                    continue
                }
                #expect(entries.isEmpty && place.upTo == place.last)
                #expect(try await world.replicas[line.from].lastSequence() == place.last)
                #expect(try await world.send(line) == false, "seed \(seed): \(line) begins again")
            }
        }
    }

    /// What one device told the other does not come back, and what it already has is not sent at all.
    @Test func onlyWhatIsMissingIsSent() async throws {
        let world = try World(devices: 2)
        let keys = (0..<30).map { DocumentKey(.clip, "clip \($0)") }
        for (step, key) in keys.enumerated() { try await world.edit(0, key, 0, step + 1) }
        try await world.replicas[1].receive(world.everything(0).filter { $0.key != keys[3] }.map { ($0.key, $0.value) })
        try await world.connect(0, 1)
        var documents = 0
        var isBusy = true
        while isBusy {
            isBusy = false
            for line in world.lines {
                while try await world.send(line) { isBusy = true }
                for case .documents(let sent, _) in world.wires[line] ?? [] { documents += sent.count }
                while try await world.deliver(line) { isBusy = true }
            }
        }
        #expect(documents == 1)
        #expect(try await world.everything(0) == world.everything(1))
    }

    /// A phone that was restored from an old backup begins with changes that have the same numbers as
    /// others that the Mac has seen.
    @Test func anOldCopyOfAFileIsNoticed() async throws {
        let world = try World(devices: 2)
        let keys = ["a", "b", "c", "d"].map { DocumentKey(.clip, $0) }
        try await world.edit(0, keys[0], 0, 1)
        try await world.backup(0)
        // The document leaves its place before the Mac sees it, and is there again in the backup.
        try await world.edit(0, keys[0], 3, 2)
        try await world.edit(0, keys[1], 0, 3)
        _ = try await world.settle()
        let place = try #require(try await world.replicas[1].seen(world.name(0)))
        #expect(try await world.replicas[0].resume(place) == place.upTo)
        try await world.restore(0)
        #expect(try await world.replicas[0].resume(place) == 0)
        for (index, key) in keys.enumerated().dropFirst(1) { try await world.edit(0, key, 0, 10 + index) }
        #expect(try await world.replicas[0].resume(place) == 0)
        _ = try await world.settle()
        #expect(try await world.everything(0) == world.everything(1))
        #expect(try await world.everything(0).count == 4)
    }

    /// The place is older than the copy. A document had left it before the Mac heard of it, and is there
    /// again in the copy.
    @Test func aPlaceFromAfterTheCopyDoesNotCount() async throws {
        let world = try World(devices: 1)
        try await world.edit(0, DocumentKey(.clip, "a"), 0, 1)
        try await world.edit(0, DocumentKey(.clip, "b"), 0, 2)
        let before = try #require(try await world.replicas[0].news(after: 0, limit: 2, size: .max).place)
        try await world.backup(0)
        try await world.edit(0, DocumentKey(.clip, "a"), 3, 3)
        let news = try await world.replicas[0].news(after: 0, limit: 1, size: .max)
        let after = try #require(news.place)
        #expect(news.entries.map(\.key.id) == ["b"] && after.upTo == 2)
        try await world.restore(0)
        #expect(try await world.replicas[0].resume(before) == 2)
        #expect(try await world.replicas[0].resume(after) == 0)
        try await world.edit(0, DocumentKey(.clip, "c"), 0, 4)
        #expect(try await world.replicas[0].resume(before) == 2)
        #expect(try await world.replicas[0].resume(after) == 0)
    }

    @Test func aDeviceThatWasAwayForAThousandRunsBeginsAnew() async throws {
        let world = try World(devices: 1)
        var first: Replica.Place?
        for run in 1...1005 {
            let replica = run == 1 ? world.replicas[0] : try Replica(path: world.files[0].path, device: 1)
            try await replica.edit { try $0.set(DocumentKey(.clip, "a"), 1, to: Data("\(run)".utf8)) }
            if run == 2 { first = try await replica.place(upTo: 2) }
            if run == 900 { #expect(try await replica.resume(first) == 2) }
            if run == 1005 { #expect(try await replica.resume(first) == 0) }
        }
    }

    /// A large document waits for a better way, and the other device knows that it is not complete.
    @Test func aLargeDocumentIsNotForgottenWhenItIsLeftOut() async throws {
        let (a, b) = (try Replica(path: ":memory:", device: 1), try Replica(path: ":memory:", device: 2))
        let (large, small) = (DocumentKey(.clip, "large"), DocumentKey(.clip, "small"))
        try await a.edit { try $0.set(large, 1, to: Data(count: 40_000)) }
        try await a.edit { try $0.set(small, 1, to: Data([1])) }

        func exchange(_ way: NearbyWay, hasOtherWay: Bool) async throws {
            let connections = (NearbyConnection(Pipe.pair(way).0, profile: .quick), NearbyConnection(Pipe.pair(way).0, profile: .quick))
            let sender = Exchange(a, with: "b", over: connections.0, original: { _ in nil })
            let receiver = Exchange(b, with: "a", over: connections.1, original: { _ in nil })
            await sender.setHasOtherWay(hasOtherWay)
            try await sender.begin(after: b.seen("a"))
            while let (message, _) = await sender.next() {
                switch message {
                case .offer(let number, let digests): await sender.want(number, try await receiver.missing(digests))
                case .documents(let documents, let place): _ = try await receiver.receive(documents, place: place)
                default: break
                }
            }
        }
        try await exchange(.bluetooth, hasOtherWay: true)
        #expect(try await b.document(large) == nil)
        #expect(try await b.document(small) != nil)
        #expect(try await b.seen("a") == nil)
        try await exchange(.bluetooth, hasOtherWay: false)
        #expect(try await b.document(large) == a.document(large))
        #expect(try await a.resume(b.seen("a")) == 2)
    }
}
