// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Darwin
import Foundation
import Testing

@testable import DeckSync

/// Originals from a file into a file, over a TCP connection on the loopback interface.
@Suite(.serialized, .timeLimit(.minutes(3)))
struct TransferTests {
    /// Two exchanges over one connection. One gives, the other one asks, and each takes the messages of the other as
    /// `NearbyLink` does.
    private final class Line: Sendable {
        let giver: Exchange
        let taker: Exchange
        let destination: Replica
        private let connections: (NearbyConnection, NearbyConnection)
        private let counter = Counter()

        actor Counter {
            private(set) var bytes = 0
            func add(_ count: Int) { bytes += count }
        }

        /// - Parameter limits: Those of both sides.
        /// - Parameter speed: Optional paced channel speed in bytes/second (uses an in-memory `Pipe` instead of TCP).
        init(
            from replica: Replica, limits: Exchange.Limits? = nil, speed: Double? = nil,
            original: @escaping @Sendable (String) async throws -> Original?
        ) async throws {
            let (left, right): (any ByteChannel, any ByteChannel) = if let speed {
                Pipe.pair(.network, speed: speed)
            } else {
                try await NearbyTests.sockets()
            }
            let key = VaultKey()
            let (caller, host) = (NearbyConnection(left, profile: .quick, isCaller: true), NearbyConnection(right, profile: .quick))
            async let opened = caller.open(as: .caller(key))
            _ = try await host.open(as: .host([key]))
            _ = try await opened
            connections = (caller, host)
            giver = Exchange(replica, with: "phone", over: caller, limits: limits, original: original)
            destination = try Replica(path: ":memory:", device: 2)
            taker = Exchange(destination, with: "mac", over: host, limits: limits, original: { _ in nil })
            let (giver, taker, counter) = (giver, taker, counter)
            await caller.setSource { await giver.next() }
            await host.setSource { await taker.next() }
            Task {
                while let message = try? await caller.next() {
                    switch message {
                    case .askForBlob(let number, let blob, let offset): await giver.give(blob, number: number, from: offset)
                    case .dropBlob(let number): await giver.drop(number)
                    default: break
                    }
                }
                await giver.end()
            }
            Task {
                while let message = try? await host.next() {
                    if case .blob(let number, let part) = message {
                        await counter.add(part.count)
                        await taker.receive(part, of: number)
                    } else if case .documents(let documents, let place) = message {
                        _ = try? await taker.receive(documents, place: place)
                    }
                }
                await taker.end()
            }
        }

        /// Bytes of originals that came over this connection.
        var received: Int { get async { await counter.bytes } }

        func cut() async {
            await connections.0.close()
            await connections.1.close()
        }
    }

    private static let id = "video"

    /// A file of `size` bytes that do not repeat within a megabyte, written a megabyte at a time.
    private static func original(_ size: Int, seed: Int, in folder: URL) throws -> URL {
        var dice = Dice(seed)
        var chunk = Data((0..<1_048_576).map { _ in UInt8(truncatingIfNeeded: dice.next()) })
        let file = folder.appending(path: "original \(seed)")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        for start in stride(from: 0, to: size, by: chunk.count) {
            chunk.replaceSubrange(0..<8, with: withUnsafeBytes(of: UInt64(start)) { Data($0) })
            try handle.write(contentsOf: chunk.prefix(size - start))
        }
        return file
    }

    private static func isSame(_ a: URL, _ b: URL) throws -> Bool {
        let (left, right) = (try FileHandle(forReadingFrom: a), try FileHandle(forReadingFrom: b))
        defer { try? left.close(); try? right.close() }
        while true {
            let (one, other) = (try left.read(upToCount: 1_048_576) ?? Data(), try right.read(upToCount: 1_048_576) ?? Data())
            guard one == other else { return false }
            if one.isEmpty { return true }
        }
    }

    /// A replica with a clip whose original has `size` bytes.
    private static func replica(size: Int, at date: Date = Date()) async throws -> (Replica, Replica.Blob) {
        let replica = try Replica(path: ":memory:", device: 1)
        try await copy(size: size, on: replica, at: date)
        return (replica, try #require(try await replica.blob(of: id)))
    }

    private static func copy(size: Int, on replica: Replica, at date: Date, id: String = id) async throws {
        let content = Clip.Content(kind: .file, type: "public.mpeg-4", text: "", length: size, blob: .init(size: size, name: "Video.mp4"))
        try await replica.edit(at: date) { try $0.write(Clip(id: id, content: content, used: date), copied: true) }
    }

    private static func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "DeckSyncTests \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The memory that the system counts for this process.
    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    private final class Peak: @unchecked Sendable {
        private let lock = NSLock()
        private var highest = 0
        func see(_ value: Int) { lock.withLock { highest = max(highest, value) } }
        var value: Int { lock.withLock { highest } }
    }

    @Test(arguments: NearbyWay.allCases)
    func aFullSliceIncludesItsHeaderAndPaddingInTheFrameBudget(_ way: NearbyWay) throws {
        let length = Exchange.Limits.of(way).part
        let budget = way == .network ? 64 * 1024 : 16 * 1024
        let message = NearbyMessage.blob(number: .max, Data(repeating: 1, count: length))
        let packed = Padding.pack(try message.encoded(), compressing: message.isCompressible)
        #expect(packed.count == budget)
        #expect(length >= budget - 32)
    }

    /// Delivery.tla: the source of the original cannot return until we have looked for the new text.
    @Test func aCopyPassesAnOriginalThatIsStillBeingChecked() async throws {
        actor Source {
            var waiting: CheckedContinuation<Original?, Never>?
            func open() async -> Original? { await withCheckedContinuation { waiting = $0 } }
            func release() { waiting?.resume(returning: .data(Data(repeating: 1, count: 1024))) }
        }
        let source = Source()
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (replica, blob) = try await Self.replica(size: 1024)
        let line = try await Line(from: replica) { _ in await source.open() }
        let place = try await replica.place(upTo: replica.lastSequence())
        let request = Task { await line.taker.ask(for: blob, size: 1024, into: folder.appending(path: "copy")) }
        try #require(try await eventually { await source.waiting != nil })
        let text = DocumentKey(.clip, "live")
        try await replica.edit { try $0.set(text, Document.content, to: Data([1])) }
        try await line.giver.begin(after: place)
        let arrived = try await eventually(.seconds(1)) { try await line.destination.document(text) != nil }
        await source.release()
        #expect(arrived)
        #expect(await request.value)
        await line.cut()
    }

    /// Neither side holds the original in memory: the giver reads a slice at a time, the taker writes each to its file.
    /// The footprint is that of the whole process, in which other suites run at the same time, so the smallest growth
    /// of up to three transfers counts.
    @Test func aLongVideoArrivesWithoutBeingHeldInMemory() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let size = 300_000_000
        let original = try Self.original(size, seed: 1, in: folder)
        let (replica, blob) = try await Self.replica(size: size)
        var growth = Int.max
        for round in 0..<3 where growth >= 16 * 1024 * 1024 {
            let line = try await Line(from: replica) { _ in .file(original) }
            let file = folder.appending(path: "partial \(round)")
            let before = Self.footprint()
            let peak = Peak()
            let isComplete = await line.taker.ask(for: blob, size: size, into: file) { _ in peak.see(Self.footprint()) }
            growth = min(growth, peak.value - before)
            #expect(isComplete)
            #expect(await line.received == size)
            #expect(try Self.isSame(file, original))
            await line.cut()
            try FileManager.default.removeItem(at: file)
        }
        #expect(growth < 16 * 1024 * 1024, "\(growth / 1024) KB more")
    }

    /// A connection that ends in the middle: the next one goes on from what the file has.
    @Test func aCutTransferGoesOnFromWhereItWas() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let size = 20_000_000
        let original = try Self.original(size, seed: 2, in: folder)
        let (replica, blob) = try await Self.replica(size: size)
        let file = folder.appending(path: "partial")
        let first = try await Line(from: replica) { _ in .file(original) }
        let isComplete = await first.taker.ask(for: blob, size: size, into: file) { bytes in
            if bytes >= size / 2 { Task { await first.cut() } }
        }
        #expect(!isComplete)
        let length = try #require(try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
        #expect(length >= size / 2 && length < size)

        let second = try await Line(from: replica) { _ in .file(original) }
        #expect(await second.taker.ask(for: blob, size: size, into: file))
        #expect(await second.received < size * 6 / 10)
        #expect(await second.received == size - length)
        #expect(try Self.isSame(file, original))
        await second.cut()
    }

    /// The clip was copied again in between, with other bytes. What came of the old copy is not taken for the new one.
    @Test func aPartialOfAnotherCopyIsNotResumed() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let size = 4_000_000
        let (old, new) = (try Self.original(size, seed: 3, in: folder), try Self.original(size, seed: 4, in: folder))
        let (replica, blob) = try await Self.replica(size: size, at: Date(timeIntervalSinceNow: -60))
        let partials = Partials(folder: folder.appending(path: "Partials"))
        let first = try await Line(from: replica) { _ in .file(old) }
        let oldFile = try partials.file(for: blob, .near("phone"))
        _ = await first.taker.ask(for: blob, size: size, into: oldFile) { bytes in
            if bytes >= size / 2 { Task { await first.cut() } }
        }
        #expect(FileManager.default.fileExists(atPath: oldFile.path))

        try await Self.copy(size: size, on: replica, at: Date())
        let copy = try #require(try await replica.blob(of: Self.id))
        let newFile = try partials.file(for: copy, .near("phone"))
        #expect(!FileManager.default.fileExists(atPath: oldFile.path))
        let second = try await Line(from: replica) { _ in .file(new) }
        #expect(await second.taker.ask(for: copy, size: size, into: newFile))
        #expect(await second.received == size)
        #expect(try Self.isSame(newFile, new))
        await second.cut()
    }

    /// The giver sends one original after another. What was asked for behind a long one is not given up while the
    /// parts of that one come.
    @Test func aRequestBehindALongOneWaitsForItsTurn() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (long, short) = (2_000_000, 100_000)
        let (video, picture) = (try Self.original(long, seed: 6, in: folder), try Self.original(short, seed: 7, in: folder))
        let replica = try Replica(path: ":memory:", device: 1)
        try await Self.copy(size: long, on: replica, at: Date(), id: "video")
        try await Self.copy(size: short, on: replica, at: Date(), id: "picture")
        let (first, second) = (try #require(try await replica.blob(of: "video")), try #require(try await replica.blob(of: "picture")))
        // Paced pipe keeps part delivery steady (~16 ms/part) well inside patience while exceeding 2x patience overall.
        var limits = Exchange.Limits.of(.network)
        (limits.part, limits.patience) = (32 * 1024, .milliseconds(400))
        let line = try await Line(from: replica, limits: limits, speed: 2_000_000) { $0 == "video" ? .file(video) : .file(picture) }
        let start = ContinuousClock.now
        async let isLong = line.taker.ask(for: first, size: long, into: folder.appending(path: "first"))
        try await Task.sleep(for: .milliseconds(50))
        let isShort = await line.taker.ask(for: second, size: short, into: folder.appending(path: "second"))
        #expect(await isLong)
        // Otherwise the test shows nothing.
        #expect(ContinuousClock.now - start > limits.patience * 2)
        #expect(isShort)
        #expect(try Self.isSame(folder.appending(path: "second"), picture))
        await line.cut()
    }

    /// The giver no longer has what was asked for, or another file: the taker drops what it has of it.
    @Test func whatDoesNotComeIsDiscarded() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let size = 1_000_000
        let original = try Self.original(size + 10, seed: 5, in: folder)
        let (replica, blob) = try await Self.replica(size: size)
        let file = folder.appending(path: "partial")
        try Data(count: 1000).write(to: file)
        let line = try await Line(from: replica) { _ in .file(original) }
        #expect(await !line.taker.ask(for: blob, size: size, into: file))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        await line.cut()
    }

    @Test func corruptPartialAndSameLengthSenderMutationAreRejectedByDigest() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let size = 256 * 1024
        let original = try Self.original(size, seed: 8, in: folder)
        let digest = try Original.file(original).digest()
        let replica = try Replica(path: ":memory:", device: 1)
        let date = Date()
        let content = Clip.Content(
            kind: .file, type: "public.mpeg-4", text: "", length: size,
            blob: .init(size: size, name: "Video.mp4", digest: digest))
        try await replica.edit(at: date) { try $0.write(Clip(id: Self.id, content: content, used: date), copied: true) }
        let blob = try #require(try await replica.blob(of: Self.id))

        let line = try await Line(from: replica) { _ in .file(original) }

        // 1) Corrupted partial prefix on taker fails digest verification and is discarded.
        let file = folder.appending(path: "partial")
        try Data(repeating: 0xAA, count: 64 * 1024).write(to: file)
        #expect(await !line.taker.ask(for: blob, size: size, digest: digest, into: file))
        #expect(!FileManager.default.fileExists(atPath: file.path))

        // 2) Pre-existing corrupt file of exact full length is re-downloaded cleanly.
        try Data(repeating: 0xBB, count: size).write(to: file)
        #expect(await line.taker.ask(for: blob, size: size, digest: digest, into: file))
        #expect(try Self.isSame(file, original))

        // 3) Sender file modified in place to the same size with different content is refused.
        let mutated = try Self.original(size, seed: 9, in: folder)
        let badLine = try await Line(from: replica) { _ in .file(mutated) }
        let clean = folder.appending(path: "clean")
        #expect(await !badLine.taker.ask(for: blob, size: size, digest: digest, into: clean))
        #expect(!FileManager.default.fileExists(atPath: clean.path))

        await line.cut()
        await badLine.cut()
    }
}
