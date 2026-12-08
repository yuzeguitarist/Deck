// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import CloudKit

/// The claim of Spec/Vault.tla as a record. CloudKit creates a record name only once, and
/// the second device gets the record of the first.
public struct CloudKeyClaim: KeyClaim {
    private static let recordName = "vault"
    private let database: CKDatabase
    private let zone: CKRecordZone.ID

    public init(database: CKDatabase, zone: CKRecordZone.ID) {
        self.database = database
        self.zone = zone
    }

    private var recordID: CKRecord.ID { CKRecord.ID(recordName: Self.recordName, zoneID: zone) }

    public func current() async throws -> VaultKey.ID? {
        do {
            return try await database.record(for: recordID)["key"] as? String
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            return nil
        }
    }

    public func create(_ id: VaultKey.ID) async throws -> VaultKey.ID {
        _ = try await database.save(CKRecordZone(zoneID: zone))
        let record = CKRecord(recordType: "Vault", recordID: recordID)
        record["key"] = id
        let (results, _) = try await database.modifyRecords(
            saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true)
        guard let result = results[recordID] else { throw CKError(.internalError) }
        do {
            _ = try result.get()
            return id
        } catch let error as CKError where error.code == .serverRecordChanged {
            guard let winner = error.serverRecord?["key"] as? String else { throw error }
            return winner
        }
    }
}
