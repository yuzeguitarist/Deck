// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

/// Originals in iCloud as rows of parts.
struct PartTests {
    private static let part = Clip.Blob.partSize

    @Test func partsCoverEveryByteOnce() {
        let part = Self.part
        let cases: [(size: Int, parts: Int)] = [(0, 0), (1, 1), (part - 1, 1), (part, 1), (part + 1, 2), (2_000_000_000, 120)]
        for (size, parts) in cases {
            let layout = Clip.Blob(size: size)
            #expect(layout.parts == parts, "\(size)")
            let ranges = (0..<layout.parts).map(layout.range(of:))
            #expect(ranges.first?.lowerBound ?? 0 == 0 && ranges.last?.upperBound ?? 0 == size)
            #expect(zip(ranges, ranges.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
            #expect(ranges.allSatisfy { !$0.isEmpty && $0.count <= part })
        }
        // A part size that this Deck does not read has no parts, and no size makes the count overflow.
        #expect(Clip.Blob(size: 100, part: 0).parts == 0 && Clip.Blob(size: 100, part: 1).parts == 0)
        #expect(Clip.Blob(size: .max, part: 1024).parts == .max / 1024 + 1)
    }

    /// With the header, the nonce and the tag of the cipher, every full part has the same length, so only the
    /// last one says something about the size.
    @Test func aFullPartSealsTo16MiBAnd63Bytes() throws {
        let sealer = Sealer(key: VaultKey())
        let full = try sealer.seal(Data(count: Self.part), as: "a", for: .blobs, compressing: false)
        #expect(full.count == 16 * 1024 * 1024 + 63)
        #expect(try sealer.seal(Data(count: Self.part - 1000), as: "a", for: .blobs, compressing: false).count == full.count)
        #expect(try sealer.open(full, as: "a", for: .blobs) == Data(count: Self.part))
    }

    @Test func partNamesAreDistinct() {
        let sealer = Sealer(key: VaultKey())
        let blob = Replica.Blob(id: "clip", stamp: Stamp(time: 7, device: 9))
        let others = [
            Replica.Blob(id: "clip", stamp: Stamp(time: 8, device: 9)), Replica.Blob(id: "clip", stamp: Stamp(time: 7, device: 10)),
            Replica.Blob(id: "clap", stamp: Stamp(time: 7, device: 9)),
        ]
        var names = Set((0..<120).map { sealer.name(of: blob, part: $0) })
        #expect(names.count == 120)
        for other in others { names.formUnion((0..<120).map { sealer.name(of: other, part: $0) }) }
        names.insert(sealer.name(of: DocumentKey(.clip, "clip")))
        #expect(names.count == 4 * 120 + 1)
        #expect(Sealer(key: VaultKey()).name(of: blob, part: 0) != sealer.name(of: blob, part: 0))
    }

    /// A part cannot be moved to another place in the row, to another copy or to another clip.
    @Test func aPartOpensOnlyUnderItsOwnName() async throws {
        let store = MemoryBlobStore()
        let blobs = CloudBlobs(store: store, sealer: Sealer(key: VaultKey()))
        let blob = Replica.Blob(id: "clip", stamp: Stamp(time: 7, device: 9))
        try await blobs.upload(Data("first".utf8), part: 0, of: blob, parts: 2)
        try await blobs.upload(Data("second".utf8), part: 1, of: blob, parts: 2)
        #expect(try await blobs.part(1, of: blob) == Data("second".utf8))
        let sealer = blobs.sealer
        let sealed = try #require(await store.fetch(sealer.name(of: blob, part: 0)) { _ in })
        for name in [
            sealer.name(of: blob, part: 1), sealer.name(of: Replica.Blob(id: "clip", stamp: Stamp(time: 8, device: 9)), part: 0),
            sealer.name(of: Replica.Blob(id: "clap", stamp: Stamp(time: 7, device: 9)), part: 0),
        ] {
            #expect(throws: SealError.rejected) { try sealer.open(sealed, as: name, for: .blobs) }
        }
    }

    private static func noise(_ count: Int, seed: Int) -> Data {
        var dice = Dice(seed)
        return Data((0..<count).map { _ in UInt8(truncatingIfNeeded: dice.next()) })
    }

    private static func file() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "DeckSyncTests \(UUID().uuidString)").appending(path: "partial")
    }

    /// While the last part is missing the file stays short and is never taken for the whole. The download goes on
    /// from the parts that the file has, and fetches a part again that was cut off while it was written.
    @Test func aDownloadGoesOnWhereItWas() async throws {
        let store = MemoryBlobStore()
        let blobs = CloudBlobs(store: store, sealer: Sealer(key: VaultKey()))
        let blob = Replica.Blob(id: "clip", stamp: Stamp(time: 7, device: 9))
        let layout = Clip.Blob(size: 5000, part: 1024)
        let data = Self.noise(layout.size, seed: 1)
        let file = Self.file()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        for index in 0..<layout.parts - 1 {
            try await blobs.upload(data.subdata(in: layout.range(of: index)), part: index, of: blob, parts: layout.parts)
        }
        #expect(try await !blobs.download(blob, layout, into: file))
        #expect(try Data(contentsOf: file) == data.prefix(4096))
        #expect(await store.fetches == 5)

        // The app ended while it wrote the fourth part.
        let handle = try FileHandle(forUpdating: file)
        try handle.truncate(atOffset: 3500)
        try handle.close()
        try await blobs.upload(data.subdata(in: layout.range(of: 4)), part: 4, of: blob, parts: layout.parts)
        let seen = Seen()
        let isComplete = try await blobs.download(blob, layout, into: file) { seen.add($0) }
        #expect(isComplete)
        #expect(try Data(contentsOf: file) == data)
        #expect(await store.fetches == 7)
        let values = seen.values
        #expect(values.first == 3072 && values.last == 5000 && values == values.sorted())
        #expect(try await blobs.download(blob, layout, into: file))
        #expect(await store.fetches == 7)
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Int] = []
        func add(_ value: Int) { lock.withLock { all.append(value) } }
        var values: [Int] { lock.withLock { all } }
    }

    /// Parts of the wrong length would make a file that is not the original.
    @Test func aPartOfTheWrongLengthIsRefused() async throws {
        let blobs = CloudBlobs(store: MemoryBlobStore(), sealer: Sealer(key: VaultKey()))
        let blob = Replica.Blob(id: "clip", stamp: Stamp(time: 7, device: 9))
        let layout = Clip.Blob(size: 2000, part: 1024)
        let file = Self.file()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try await blobs.upload(Data(count: 1024), part: 0, of: blob, parts: 2)
        try await blobs.upload(Data(count: 1000), part: 1, of: blob, parts: 2)
        await #expect(throws: SealError.rejected) { try await blobs.download(blob, layout, into: file) }
        #expect(try Data(contentsOf: file).count == 1024)
    }

    /// Only an original of one part is compressed. One of many parts would be held three times in memory.
    @Test func onlyAnOriginalOfOnePartIsCompressed() async throws {
        let store = MemoryBlobStore()
        let blobs = CloudBlobs(store: store, sealer: Sealer(key: VaultKey()))
        let blob = Replica.Blob(id: "clip", stamp: Stamp(time: 7, device: 9))
        let text = Data(String(repeating: "Deck ", count: 2000).utf8)
        try await blobs.upload(text, part: 0, of: blob, parts: 1)
        try await blobs.upload(text, part: 1, of: blob, parts: 2)
        let one = try #require(await store.fetch(blobs.sealer.name(of: blob, part: 0)) { _ in })
        let many = try #require(await store.fetch(blobs.sealer.name(of: blob, part: 1)) { _ in })
        #expect(one.count < text.count / 4 && many.count > text.count)
        #expect(try await blobs.part(0, of: blob) == text)
        #expect(try await blobs.part(1, of: blob) == text)
    }

    /// The device that copied chooses the size of the parts, and every other device takes it from the clip.
    @Test func thePartSizeTravelsWithTheClip() throws {
        var content = Clip.Content(kind: .file, type: "public.movie", text: "", blob: .init(size: 5_000_000, name: "Film.mov", part: 1_000_000))
        #expect(try Clip.Content(decoding: content.encoded()).blob == content.blob)
        #expect(try Clip.Content(decoding: content.encoded()).blob?.parts == 5)
        // One that a development build wrote without it has the standard size.
        content.blob?.part = 0
        #expect(try Clip.Content(decoding: content.encoded()).blob?.part == Clip.Blob.partSize)
    }

    @Test func partialsBelongToOneCopy() throws {
        let folder = Self.file().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let partials = Partials(folder: folder)
        let (old, new) = (Replica.Blob(id: "abc", stamp: Stamp(time: 1, device: 2)), Replica.Blob(id: "abc", stamp: Stamp(time: 3, device: 2)))
        let other = Replica.Blob(id: "abcd", stamp: Stamp(time: 1, device: 2))
        for file in [try partials.file(for: old, .cloud), try partials.file(for: old, .near("mac")), try partials.file(for: other, .cloud)] {
            FileManager.default.createFile(atPath: file.path, contents: Data([1]))
        }
        let cloud = try partials.file(for: new, .cloud)
        #expect(cloud.lastPathComponent == "abc-3-2-cloud")
        #expect(try partials.file(for: new, .near("mac")) != cloud)
        // The files of the old copy are gone, those of another clip stay.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["abcd-1-2-cloud"])
        // An id that is no safe file name is not used as one.
        let strange = try partials.file(for: Replica.Blob(id: "../../a b", stamp: Stamp(time: 1, device: 2)), .cloud)
        #expect(strange.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(!strange.lastPathComponent.contains("/") && !strange.lastPathComponent.contains(".."))
    }
}
