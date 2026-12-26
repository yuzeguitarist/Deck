// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import Foundation

/// The claim of Spec/Vault.tla and Spec/Switch.tla as a record. CloudKit creates a record name only once
/// and saves a change only to the version that it was made from.
struct CloudKeyClaim: KeyClaim {
    let database: CKDatabase

    private var recordID: CKRecord.ID { CKRecord.ID(recordName: "claim", zoneID: CloudZones.claim) }

    private func claim(_ record: CKRecord) throws -> VaultClaim {
        guard let body = record["body"] as? Data, var claim = try? PropertyListDecoder().decode(VaultClaim.self, from: body) else { throw SealError.malformed }
        claim.version = record.systemFields
        return claim
    }

    private func fill(_ record: CKRecord, _ claim: VaultClaim) throws {
        var claim = claim
        claim.version = Data()
        record["body"] = try PropertyListEncoder.binary.encode(claim)
    }

    func current() async throws -> VaultClaim? {
        do {
            return try claim(try await database.record(for: recordID))
        } catch let error as CKError where error.code == .unknownItem || error.code.isMissingZone {
            return nil
        }
    }

    func create(_ claim: VaultClaim) async throws -> VaultClaim {
        _ = try await database.save(CKRecordZone(zoneID: CloudZones.claim))
        let record = CKRecord(recordType: "Vault", recordID: recordID)
        try fill(record, claim)
        do {
            return try self.claim(try await save(record))
        } catch let error as CKError where error.code == .serverRecordChanged {
            guard let winner = error.serverRecord else { throw error }
            return try self.claim(winner)
        }
    }

    func replace(_ old: VaultClaim, with new: VaultClaim) async throws -> VaultClaim? {
        guard let record = CKRecord(systemFields: old.version) else { throw SealError.malformed }
        try fill(record, new)
        do {
            return try claim(try await save(record))
        } catch let error as CKError where error.code == .serverRecordChanged || error.code == .unknownItem || error.code.isMissingZone {
            return nil
        }
    }

    func restore(_ claim: VaultClaim) async throws -> VaultClaim {
        _ = try await database.save(CKRecordZone(zoneID: CloudZones.claim))
        let record: CKRecord
        do {
            record = try await database.record(for: recordID)
        } catch let error as CKError where error.code == .unknownItem {
            record = CKRecord(recordType: "Vault", recordID: recordID)
        }
        try fill(record, claim)
        return try self.claim(try await save(record))
    }

    private func save(_ record: CKRecord) async throws -> CKRecord {
        let (results, _) = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: true)
        guard let result = results[record.recordID] else { throw CKError(.internalError) }
        return try result.get()
    }
}
