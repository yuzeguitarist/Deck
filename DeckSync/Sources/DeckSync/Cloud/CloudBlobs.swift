// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import CloudKit
import Foundation

/// Pictures and files. In iCloud the data of one copy of a clip is a row of parts, each a record of its own and
/// sealed on its own, so that an upload or a download that was cut goes on from the part where it was.
public struct CloudBlobs: Sendable {
    /// The largest original that is synced, in bytes. Decimal, as iOS shows sizes: this is "2 GB" in Files.
    public static let sizeLimit = 2_000_000_000

    private let store: any BlobStore
    let sealer: Sealer

    public init(database: CKDatabase, sealer: Sealer) {
        self.init(store: CloudBlobStore(database: database, zoneID: CloudZones(sealer.key.id).blobs), sealer: sealer)
    }

    init(store: any BlobStore, sealer: Sealer) {
        self.store = store
        self.sealer = sealer
    }

    /// Seals part `index` of the data of a copy and saves it. Only data of one part is compressed: larger data is
    /// mostly video, and compressing takes three times the size in memory.
    func upload(_ plain: Data, part index: Int, of blob: Replica.Blob, parts: Int) async throws {
        let name = sealer.name(of: blob, part: index)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try sealer.seal(plain, as: name, for: .blobs, compressing: parts == 1).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try await store.save(name, file: file, suite: sealer.suite)
    }

    /// Part `index` of the data of a copy, or nil when iCloud does not have it.
    func part(_ index: Int, of blob: Replica.Blob, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Data? {
        let name = sealer.name(of: blob, part: index)
        guard let sealed = try await store.fetch(name, progress: progress) else { return nil }
        return try sealer.open(sealed, as: name, for: .blobs)
    }

    /// Brings the data of a copy into `file` part by part, and goes on from the parts that the file has.
    ///
    /// - Parameter progress: Bytes that are in the file.
    /// - Returns: Whether the file is complete. A part that iCloud does not have yet ends the download, and the
    ///   file keeps the parts before it.
    func download(
        _ blob: Replica.Blob, _ layout: Clip.Blob, into file: URL, progress: @escaping @Sendable (Int) -> Void = { _ in }
    ) async throws -> Bool {
        guard layout.parts > 0 else { return false }
        if !FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        let length = Int(try handle.seekToEnd())
        guard length != layout.size else { return true }
        // A part that was cut off while it was written is fetched again.
        let first = length > layout.size ? 0 : length / layout.part
        try handle.truncate(atOffset: UInt64(first * layout.part))
        progress(first * layout.part)
        for index in first..<layout.parts {
            let range = layout.range(of: index)
            let before = range.lowerBound
            guard let plain = try await part(index, of: blob, progress: { progress(before + Int($0 * Double(range.count))) }) else { return false }
            // A part of another length would make a file that is not the original.
            guard plain.count == range.count else { throw SealError.rejected }
            try handle.write(contentsOf: plain)
            try handle.synchronize()
            progress(range.upperBound)
        }
        return true
    }

    /// The parts of a copy that iCloud has, sealed with the suite that this device uses.
    func present(_ blob: Replica.Blob, parts: Int) async throws -> Set<Int> {
        let names = (0..<parts).map { sealer.name(of: blob, part: $0) }
        let suites = try await store.suites(of: names)
        return Set(names.indices.filter { (suites[names[$0]] ?? nil) == sealer.suite })
    }

    /// When iCloud got the newest of these parts of a copy, or nil when it has none of them.
    func lastSaved(_ blob: Replica.Blob, parts: Range<Int>) async throws -> Date? {
        try await store.dates(of: parts.map { sealer.name(of: blob, part: $0) }).values.max()
    }

    /// Deletes every part, also those that were saved and never counted.
    func delete(_ blob: Replica.Blob, parts: Int) async throws {
        try await store.delete((0..<parts).map { sealer.name(of: blob, part: $0) })
    }

    /// Of every copy, the first part that iCloud does not have, or has sealed with a suite that this device would not
    /// use any more. Copies that iCloud has completely are left out.
    func missing(_ blobs: [(blob: Replica.Blob, parts: Int)]) async throws -> [(blob: Replica.Blob, from: Int)] {
        let names = blobs.map { blob, parts in (0..<parts).map { sealer.name(of: blob, part: $0) } }
        let suites = try await store.suites(of: names.flatMap { $0 })
        return zip(blobs, names).compactMap { item, names in
            names.firstIndex { (suites[$0] ?? nil) != sealer.suite }.map { (item.blob, $0) }
        }
    }
}
