// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import CloudKit
import Foundation

/// Sends what is unsent once and at once, for an extension that lives for a few seconds.
///
/// It uses no sync engine: there can be only one for a database, and it belongs to the app.
/// The app finds out later that the records are already there.
public struct CloudCourier: Sendable {
    private let replica: Replica
    private let database: CKDatabase
    private let keys: VaultKeyring
    private let original: @Sendable (String) async -> Original?

    public init(replica: Replica, database: CKDatabase, keys: VaultKeyring, original: @escaping @Sendable (String) async -> Original?) {
        self.replica = replica
        self.database = database
        self.keys = keys
        self.original = original
    }

    /// An extension has little memory, and sealing takes three times the size. The app sends what is
    /// larger.
    static let sizeLimit = 8 * 1024 * 1024

    /// An original of one part that fits into the memory of an extension.
    static func takes(_ task: Replica.BlobTask) -> Bool {
        task.action == .upload && task.parts == 1 && task.done == 0 && task.size <= sizeLimit
    }

    /// Does nothing when the app has not agreed on a key with the other devices yet, or when sync
    /// waits for the person to turn it on again.
    public func send(limit: Int = 20) async throws {
        guard try await replica.state(CloudLink.StateKey.pause) == nil, let known = try await replica.state("key").map({ String(decoding: $0, as: UTF8.self) }),
            let key = try keys.key(known), try await CloudKeyClaim(database: database).current()?.key == known
        else { return }
        // The app has not heard yet when another key counts. Then it sends everything with that one.
        let sealer = Sealer(key: key)
        try await replica.adopt(sealer)

        var sent: [CKRecord.ID: Replica.Outgoing] = [:]
        var records: [CKRecord] = []
        for name in try await replica.unsentNames(.now).prefix(limit) {
            guard let outgoing = try await replica.outgoing(name) else { continue }
            let id = CKRecord.ID(recordName: name, zoneID: CloudZones(known).documents)
            let record = outgoing.base.flatMap(CKRecord.init(systemFields:)) ?? CKRecord(recordType: CloudLink.recordType, recordID: id)
            record["body"] = try SealedDocument.seal(outgoing.key, outgoing.document, as: name, with: sealer)
            records.append(record)
            sent[id] = outgoing
        }
        guard !records.isEmpty else { return }
        let (results, _) = try await database.modifyRecords(
            saving: records, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false)
        for (id, result) in results {
            guard let outgoing = sent[id], let record = try? result.get() else { continue }
            try await replica.confirm(outgoing, base: record.systemFields)
        }

        let blobs = CloudBlobs(database: database, sealer: sealer)
        for task in try await replica.blobTasks(limit: limit) where Self.takes(task) {
            // The size comes from the file system first. Nothing larger is read.
            guard let layout = try await replica.layout(of: task.blob), layout.size == task.size,
                let original = await original(task.blob.id), (try? original.size()) == task.size
            else { continue }
            let reader = try OriginalReader(original)
            guard reader.size == task.size, try reader.matches(digest: layout.digest) else { continue }
            let data = try reader.read(0..<task.size)
            try await blobs.upload(data, part: 0, of: task.blob, parts: 1)
            if let counted = try await replica.saved(task, through: 1) { try await replica.finish(counted) }
        }
    }
}
