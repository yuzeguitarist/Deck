// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import CloudKit
public import Foundation

/// Pictures and files.
public struct CloudBlobs: Sendable {
    /// The largest original that is synced.
    public static let sizeLimit = 45 * 1024 * 1024

    private let database: CKDatabase
    private let sealer: Sealer

    public init(database: CKDatabase, sealer: Sealer) {
        self.database = database
        self.sealer = sealer
    }

    private var zoneID: CKRecordZone.ID { CloudZones(sealer.key.id).blobs }

    private func recordID(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zoneID) }

    /// Data over the limit stays on this device.
    public func upload(_ data: Data, as blob: Replica.Blob) async throws {
        guard data.count <= Self.sizeLimit else { return }
        let name = sealer.name(of: blob)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try sealer.seal(data, as: name, for: .blobs).write(to: file, options: .atomic)
        defer { try? FileManager.default.removeItem(at: file) }
        let record = CKRecord(recordType: "Blob", recordID: recordID(name))
        record["body"] = CKAsset(fileURL: file)
        // Says without a download whether it has to be sealed again.
        record["suite"] = Int(sealer.suite.rawValue)
        do {
            try await save(record)
        } catch let error as CKError where error.code == .zoneNotFound {
            _ = try await database.save(CKRecordZone(zoneID: zoneID))
            try await save(record)
        }
    }

    /// What one name stands for never changes, so a second upload of it may overwrite the first.
    private func save(_ record: CKRecord) async throws {
        let (results, _) = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
        _ = try results[record.recordID]?.get()
    }

    public func download(_ blob: Replica.Blob) async throws -> Data? {
        let name = sealer.name(of: blob)
        do {
            let record = try await database.record(for: recordID(name))
            guard let url = (record["body"] as? CKAsset)?.fileURL else { return nil }
            return try sealer.open(Data(contentsOf: url, options: .mappedIfSafe), as: name, for: .blobs)
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            return nil
        }
    }

    /// Those of `blobs` that are not in iCloud, or sealed with a suite that this device would not use any
    /// more.
    func missing(_ blobs: [Replica.Blob]) async throws -> [Replica.Blob] {
        var missing: [Replica.Blob] = []
        for start in stride(from: 0, to: blobs.count, by: 200) {
            let part = Dictionary(blobs[start..<min(start + 200, blobs.count)].map { (recordID(sealer.name(of: $0)), $0) }) { first, _ in first }
            do {
                let results = try await database.records(for: Array(part.keys), desiredKeys: ["suite"])
                missing += try Self.missing(part, by: results, suite: sealer.suite)
            } catch let error as CKError where error.code == .zoneNotFound {
                return blobs
            }
        }
        return missing
    }

    /// Throws when a record could not be looked up, since it may be missing as well. Then the search is not
    /// over and starts again later.
    static func missing(
        _ part: [CKRecord.ID: Replica.Blob], by results: [CKRecord.ID: Result<CKRecord, any Error>], suite: SuiteID
    ) throws -> [Replica.Blob] {
        var missing: [Replica.Blob] = []
        for (id, blob) in part {
            guard let result = results[id] else { throw CKError(.internalError) }
            do {
                if try result.get()["suite"] as? Int != Int(suite.rawValue) { missing.append(blob) }
            } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
                missing.append(blob)
            }
        }
        return missing
    }

    public func delete(_ blob: Replica.Blob) async throws {
        do {
            _ = try await database.deleteRecord(withID: recordID(sealer.name(of: blob)))
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            return
        }
    }
}
