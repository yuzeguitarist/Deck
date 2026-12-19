// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

// Run with the other file transfers, outside their process-wide footprint measurement.
extension TransferTests {
    private static let mib = 1024 * 1024

    /// Two independent, rate-limited paths. Count all bytes including framing and the failed path.
    enum Scenario: CaseIterable { case single, both, cutFirst, cutSecond, cancel, noDigest, lowPower }

    @Test(arguments: Scenario.allCases)
    func twoPeersShareTheWorkAndOneCanFinishBothRanges(_ scenario: Scenario) async throws {
        let room = Room(networkSpeed: Double(12 * Self.mib))
        let key = VaultKey()
        let a = try Device("a", 1, in: room, ways: [.network], paired: key)
        let b = try Device("b", 2, in: room, ways: [.network], paired: key)
        let phone = try Device("phone", 3, in: room, model: .phone, ways: [.network], paired: key, lowPower: scenario == .lowPower)
        defer { try? FileManager.default.removeItem(at: phone.partials) }
        let size = 10 * Self.mib + 1
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = try Self.original(size, seed: 3, in: folder)
        let layout = Clip.Blob(size: size, digest: scenario == .noDigest ? nil : try Original.file(original).digest())
        let content = Clip.Content(kind: .image, type: "public.png", text: "", blob: layout)
        try await a.replica.edit { try $0.write(Clip(id: "item", content: content, used: .now), copied: true) }
        await a.log.put(.file(original), for: "item")
        await b.log.put(.file(original), for: "item")
        await room.setReach("a", "b", .network, false)
        let devices = scenario == .single ? [a, phone] : [a, b, phone]
        for device in devices { try await device.link.start() }
        try #require(try await eventually { try await phone.replica.blob(of: "item") != nil })
        if scenario != .single { try #require(try await eventually { try await b.replica.blob(of: "item") != nil }) }
        try #require(try await eventually { await phone.link.peers.count == devices.count - 1 })
        let before = await room.written(.network)
        let download = Task { try await phone.link.blob("item") }
        if scenario != .single, scenario != .noDigest, scenario != .lowPower {
            let both = try await eventually(.seconds(2)) {
                let pair = await (room.written("a", "phone"), room.written("b", "phone"))
                return min(pair.0, pair.1) > Self.mib
            }
            #expect(both)
        }
        if scenario == .cutFirst { await room.setReach("a", "phone", .network, false) }
        if scenario == .cutSecond { await room.setReach("b", "phone", .network, false) }
        if scenario == .cancel {
            download.cancel()
            await #expect(throws: CancellationError.self) { try await download.value }
            let blob = try #require(try await phone.replica.blob(of: "item"))
            let partials = Partials(folder: phone.partials)
            let saved = try partials.file(for: blob, .near("another"), digest: layout.digest)
            let length = try #require(try saved.resourceValues(forKeys: [.fileSizeKey]).fileSize)
            #expect(length > 0 && length < size / 2)
            partials.keepPrefix(saved, of: blob, layout: layout)
        }
        let result = try await (scenario == .cancel ? phone.link.blob("item") : download.value)
        let file = try #require(result)
        let sent = await room.written(.network) - before
        #expect(try Self.isSame(original, file))
        if scenario == .noDigest || scenario == .lowPower { #expect(await room.written("b", "phone") < Self.mib) }
        if scenario != .cancel { #expect(sent < size + Self.mib / 2) }
        for device in devices { await device.link.stop() }
    }

    @Test func interruptedRangesNeverAdvertiseAHoleAsACompletePrefix() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let partials = Partials(folder: folder)
        let blob = Replica.Blob(id: "copy", stamp: Stamp(time: 1, device: 1))
        let digest = try Original.data(Data(repeating: 2, count: 32)).digest()
        let file = try partials.file(for: blob, .ranges, digest: digest)
        try Data(repeating: 0, count: 30).write(to: file)
        let fresh = try partials.file(for: blob, .ranges, digest: digest)
        #expect(!FileManager.default.fileExists(atPath: fresh.path))
    }

    @Test func aResumedFileStaysInPlaceWhenTheLastWriteCompletesIt() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let partials = Partials(folder: folder)
        let blob = Replica.Blob(id: "copy", stamp: Stamp(time: 1, device: 1))
        let data = Data(repeating: 9, count: 2600)
        let digest = try Original.data(data).digest()
        let layout = Clip.Blob(size: data.count, part: 1024, digest: digest)
        try data.prefix(1500).write(to: partials.file(for: blob, .cloud))
        let file = try partials.file(for: blob, .cloud, digest: digest)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: data.dropFirst(1500))
        try handle.close()
        partials.keepPrefix(file, of: blob, layout: layout)
        #expect(try Data(contentsOf: file) == data)
    }

    @Test func aCloudMissDoesNotEraseAClosedVerifiedPrefix() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let partials = Partials(folder: folder)
        let blob = Replica.Blob(id: "copy", stamp: Stamp(time: 1, device: 1))
        let bytes = Data(repeating: 9, count: 2600)
        let digest = try Original.data(bytes).digest()
        let layout = Clip.Blob(size: bytes.count, part: 1024, digest: digest)
        let file = try partials.file(for: blob, .near("a"), digest: digest)
        try bytes.prefix(1500).write(to: file)
        partials.keepPrefix(file, of: blob, layout: layout)
        let old = try partials.file(for: blob, .near("b"))
        #expect(!FileManager.default.fileExists(atPath: old.path))
        let cloud = try partials.file(for: blob, .cloud, digest: digest)
        let store = MemoryBlobStore()
        let blobs = CloudBlobs(store: store, sealer: Sealer(key: VaultKey()))
        #expect(try await !blobs.download(blob, layout, into: cloud))
        partials.keepPrefix(cloud, of: blob, layout: layout)
        let another = try partials.file(for: blob, .near("b"), digest: digest)
        #expect(try Data(contentsOf: another) == bytes.prefix(1500))
        partials.keepPrefix(another, of: blob, layout: layout)
        for i in 1...2 { try await blobs.upload(bytes.subdata(in: layout.range(of: i)), part: i, of: blob, parts: 3) }
        let resumed = try partials.file(for: blob, .cloud, digest: digest)
        #expect(try await blobs.download(blob, layout, into: resumed))
        #expect(try Data(contentsOf: resumed) == bytes)
        #expect(await store.fetches == 3)
    }

    @Test func measuredThroughputAndRecentFailuresRankSources() {
        let start = ContinuousClock.now
        var a = SourceQuality()
        var b = SourceQuality()
        a.record(bytes: Self.mib, elapsed: .milliseconds(50), complete: true, now: start)
        b.record(bytes: Self.mib, elapsed: .milliseconds(250), complete: true, now: start)
        #expect(a.cost(bytes: Self.mib, now: start) < b.cost(bytes: Self.mib, now: start))
        a.record(bytes: 0, elapsed: .seconds(2), complete: false, now: start)
        #expect(a.cost(bytes: Self.mib, now: start) > b.cost(bytes: Self.mib, now: start))
        #expect(a.cost(bytes: Self.mib, now: start + .seconds(31)).isFinite)
    }
}
