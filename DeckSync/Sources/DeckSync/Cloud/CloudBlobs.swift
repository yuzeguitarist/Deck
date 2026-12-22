// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import CloudKit
import Foundation

/// Pictures and files. In iCloud the data of one copy of a clip is a row of parts, each a record of its own and
/// sealed on its own, so that an upload or a download that was cut goes on from the part where it was.
public struct CloudBlobs: Sendable {
    /// The largest original that is synced, in bytes. Decimal, as iOS shows sizes: this is "2 GB" in Files.
    public static let sizeLimit = Clip.Blob.sizeLimit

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
        let file = try sealedFile(plain, as: name, compressing: parts == 1)
        defer { try? FileManager.default.removeItem(at: file) }
        try await store.save(name, file: file, suite: sealer.suite)
    }

    /// Originals of one part travel together. Each keeps its own name, sealed file and answer.
    func upload(_ originals: [Replica.Blob: Data]) async -> [Replica.Blob: Result<Void, any Error>] {
        var files: [String: URL] = [:]
        defer { for file in files.values { try? FileManager.default.removeItem(at: file) } }
        var results: [Replica.Blob: Result<Void, any Error>] = [:]
        var names: [Replica.Blob: String] = [:]
        for (blob, data) in originals {
            do {
                let name = sealer.name(of: blob, part: 0)
                files[name] = try sealedFile(data, as: name, compressing: true)
                names[blob] = name
            } catch {
                results[blob] = .failure(error)
            }
        }
        guard !files.isEmpty else { return results }
        do {
            try Task.checkCancellation()
            let saved = try await store.save(files, suite: sealer.suite)
            for (blob, name) in names { results[blob] = saved[name] ?? .failure(CKError(.internalError)) }
        } catch {
            for blob in names.keys { results[blob] = .failure(error) }
        }
        return results
    }

    private func sealedFile(_ data: Data, as name: String, compressing: Bool) throws -> URL {
        try Task.checkCancellation()
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try sealer.seal(data, as: name, for: .blobs, compressing: compressing).write(to: file, options: .atomic)
        return file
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
        var isClosed = false
        defer { if !isClosed { try? handle.close() } }
        var length = Int(try handle.seekToEnd())
        if length == layout.size {
            if let expected = layout.digest {
                if (try? Original.digest(of: handle, size: layout.size)) == expected { return true }
                // Pre-existing file of matching length is corrupt; re-fetch from part 0.
                try handle.truncate(atOffset: 0)
                length = 0
            } else {
                return true
            }
        }
        // A part that was cut off while it was written is fetched again.
        let first = length > layout.size ? 0 : length / layout.part
        if length > layout.size { try handle.truncate(atOffset: 0) }
        try handle.seek(toOffset: UInt64(first * layout.part))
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
        if let expected = layout.digest {
            let actual = try Original.digest(of: handle, size: layout.size)
            guard actual == expected else {
                try? handle.close()
                isClosed = true
                try? FileManager.default.removeItem(at: file)
                throw SealError.rejected
            }
        }
        return true
    }

    /// Recheck the record of a successful parallel save without downloading the asset.
    func hasCurrentPart(_ index: Int, of blob: Replica.Blob) async throws -> Bool {
        let name = sealer.name(of: blob, part: index)
        return try await store.suites(of: [name])[name] == sealer.suite
    }

    /// Missing records need no asset fetch. A present record without a suite still needs to be opened.
    func present(_ blob: Replica.Blob, parts: Int) async throws -> (current: Set<Int>, outdated: Set<Int>) {
        guard Clip.Blob.partCounts.contains(parts) else { return ([], []) }
        let names = (0..<parts).map { sealer.name(of: blob, part: $0) }
        let suites = try await store.suites(of: names)
        var current = Set<Int>()
        var outdated = Set<Int>()
        for (index, name) in names.enumerated() {
            guard let suite = suites[name] else { continue }
            if suite == sealer.suite { current.insert(index) } else { outdated.insert(index) }
        }
        return (current, outdated)
    }

    /// The failed fetch already ruled out this part. Only its neighbours can show an upload in progress.
    func lastSaved(_ blob: Replica.Blob, missing index: Int, parts: Int) async throws -> Date? {
        guard Clip.Blob.partCounts.contains(parts), (0..<parts).contains(index), parts > 1 else { return nil }
        let others = (max(0, index - 1)..<parts).filter { $0 != index }
        return try await store.dates(of: others.map { sealer.name(of: blob, part: $0) }).values.max()
    }

    /// Deletes a bounded suffix, including parts that were saved and never counted.
    func delete(_ blob: Replica.Blob, parts: Int, from first: Int = 0) async throws {
        guard first >= 0, parts > first, Clip.Blob.partCounts.contains(parts - first) else { return }
        try await store.delete((first..<parts).map { sealer.name(of: blob, part: $0) })
    }

    /// Of every copy, the first part that iCloud does not have, or has sealed with a suite that this device would not
    /// use any more. Copies that iCloud has completely are left out.
    func missing(_ blobs: [(blob: Replica.Blob, parts: Int)]) async throws -> [(blob: Replica.Blob, from: Int)] {
        var missing: [(Replica.Blob, Int)] = []
        var remaining = blobs[...]
        while !remaining.isEmpty {
            try Task.checkCancellation()
            var page: [(Replica.Blob, [String])] = []
            var available = Clip.Blob.partCounts.upperBound
            while let next = remaining.first {
                guard Clip.Blob.partCounts.contains(next.parts) else {
                    remaining.removeFirst()
                    continue
                }
                guard next.parts <= available else { break }
                page.append((next.blob, (0..<next.parts).map { sealer.name(of: next.blob, part: $0) }))
                available -= next.parts
                remaining.removeFirst()
            }
            if page.isEmpty { break }
            let suites = try await store.suites(of: page.flatMap { $0.1 })
            for (blob, names) in page {
                if let first = names.firstIndex(where: { (suites[$0] ?? nil) != sealer.suite }) {
                    missing.append((blob, first))
                }
            }
        }
        return missing
    }
}
