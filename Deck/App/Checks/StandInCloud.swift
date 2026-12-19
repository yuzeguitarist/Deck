// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import DeckSync
import Foundation

/// iCloud in memory: one zone with change tags, refused saves and deletes, and the data of clips.
actor StandInCloud: ClipBlobSource {
    private struct Record { var body: Data; var tag: Int }

    private let sealer = Sealer(key: VaultKey())
    private var records: [String: Record] = [:]
    private var log: [(tag: Int, name: String)] = []
    private var lastTag = 0
    private var read: [UInt64: Int] = [:]
    private var blobs: [String: Data] = [:]
    private(set) var blobRequests = 0

    /// Sends and receives everything there is.
    func exchange(with replica: Replica) async throws {
        try await replica.adopt(sealer)
        try await receive(replica)
        for name in try await replica.unsentNames() {
            guard let outgoing = try await replica.outgoing(name) else { continue }
            let base = outgoing.base.flatMap { Int(String(decoding: $0, as: UTF8.self)) }
            guard records[name]?.tag == base else { throw Failure(description: "a save was refused right after everything was received") }
            let tag = save(try SealedDocument.seal(outgoing.key, outgoing.document, as: name, with: sealer), as: name)
            try await replica.confirm(outgoing, base: Data(String(tag).utf8))
        }
    }

    private func receive(_ replica: Replica) async throws {
        let names = Set(log.filter { $0.tag > read[replica.device] ?? 0 }.map(\.name)).sorted()
        read[replica.device] = lastTag
        var incoming: [Replica.Incoming] = []
        for name in names {
            guard let record = records[name] else { continue }
            let (key, document) = try SealedDocument.open(record.body, as: name, with: sealer)
            incoming.append(.init(name: name, key: key, document: document, base: Data(String(record.tag).utf8)))
        }
        try await replica.merge(incoming)
        let deleted = names.filter { records[$0] == nil }
        // Only old tombstones are ever removed, so this is months later.
        if !deleted.isEmpty { try await replica.gone(deleted, now: Date(timeIntervalSinceNow: 2 * Replica.tombstoneLifetime)) }
    }

    private func save(_ body: Data, as name: String) -> Int {
        lastTag += 1
        records[name] = Record(body: body, tag: lastTag)
        log.append((lastTag, name))
        return lastTag
    }

    /// Takes a record away as iCloud does with old tombstones.
    func remove(_ key: DocumentKey) {
        lastTag += 1
        let name = sealer.name(of: key)
        records[name] = nil
        log.append((lastTag, name))
    }

    func put(_ blob: Data, for clipID: String) { blobs[clipID] = blob }

    func drop(_ clipID: String) { blobs[clipID] = nil }

    /// Like a download from iCloud, a file that the caller moves away.
    func blob(for clipID: String, allowingCloud: Bool) async throws -> Original? {
        guard allowingCloud else { return nil }
        blobRequests += 1
        guard let blob = blobs[clipID] else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("deck-stand-in-cloud", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(UUID().uuidString)
        try blob.write(to: file)
        return .file(file)
    }

    struct Failure: Error, CustomStringConvertible { let description: String }
}
#endif
