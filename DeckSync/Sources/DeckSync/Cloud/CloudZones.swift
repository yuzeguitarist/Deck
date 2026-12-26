// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import Foundation

/// The zones for what is sealed with one key. When the key is replaced, they go as a whole.
struct CloudZones {
    let documents: CKRecordZone.ID
    /// In a zone of their own that nobody reads as a whole.
    let blobs: CKRecordZone.ID
    let relay: CKRecordZone.ID

    /// The claim is in no zone of a key.
    static let claim = CKRecordZone.ID(zoneName: "Vault")

    init(_ key: VaultKey.ID) {
        documents = CKRecordZone.ID(zoneName: "Documents-\(key.prefix(16))")
        blobs = CKRecordZone.ID(zoneName: "Blobs-\(key.prefix(16))")
        relay = CKRecordZone.ID(zoneName: "Relay-\(key.prefix(16))")
    }

    var all: [CKRecordZone.ID] { [documents, blobs, relay] }
}

extension CKError.Code {
    /// The zone is not there: it was never made, or the person deleted Deck's data in the settings of iCloud.
    var isMissingZone: Bool { self == .zoneNotFound || self == .userDeletedZone }
}

struct CloudVaultZones: VaultZones {
    let database: CKDatabase

    func documents(of key: VaultKey, since token: Data?) async throws -> VaultPage? {
        let known = try token.flatMap { try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
        do {
            let page = try await database.recordZoneChanges(inZoneWith: CloudZones(key.id).documents, since: known)
            let (documents, unreadable) = try Self.contents(page.modificationResultsByID.mapValues { $0.map(\.record) }, with: Sealer(key: key))
            let archived = try NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true)
            return VaultPage(documents: documents, unreadable: unreadable, token: archived, isLast: !page.moreComing)
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            return nil
        } catch let error as CKError where error.code == .changeTokenExpired && token != nil {
            return try await self.documents(of: key, since: nil)
        }
    }

    /// A record that did not come counts as unreadable, so that the zone is read again from the same place
    /// before it is deleted.
    static func contents(
        _ results: [CKRecord.ID: Result<CKRecord, any Error>], with sealer: Sealer
    ) throws -> (documents: [(DocumentKey, Document)], unreadable: Int) {
        var documents: [(DocumentKey, Document)] = []
        var unreadable = 0
        for result in results.values {
            guard let record = try? result.get() else {
                unreadable += 1
                continue
            }
            guard record.recordType == CloudLink.recordType, let body = record["body"] as? Data else { continue }
            do {
                documents.append(try SealedDocument.open(body, as: record.recordID.recordName, with: sealer))
            } catch SealError.unknownVersion, SealError.unknownSuite, SealError.refusedSuite, WireError.unsupported {
                unreadable += 1
            } catch is SealError, is WireError {
                // Damaged. No device can read it.
            }
        }
        return (documents, unreadable)
    }

    func delete(_ key: VaultKey.ID) async throws {
        let zones = CloudZones(key).all
        let (_, results) = try await database.modifyRecordZones(saving: [], deleting: zones)
        try Self.checkDeleted(zones, results)
    }

    /// Throws unless every zone is gone. Then the key stays in the claim, and the next tidy deletes them again.
    static func checkDeleted(_ zones: [CKRecordZone.ID], _ results: [CKRecordZone.ID: Result<Void, any Error>]) throws {
        for zone in zones {
            guard let result = results[zone] else { throw CKError(.internalError) }
            do {
                try result.get()
            } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
                // A key may never have had blobs or messages.
            }
        }
    }
}
