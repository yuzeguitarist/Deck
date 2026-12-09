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

struct CloudVaultZones: VaultZones {
    let database: CKDatabase

    func documents(of key: VaultKey, since token: Data?) async throws -> VaultPage? {
        let sealer = Sealer(key: key)
        let known = try token.flatMap { try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) }
        do {
            let page = try await database.recordZoneChanges(inZoneWith: CloudZones(key.id).documents, since: known)
            var documents: [(DocumentKey, Document)] = []
            var unreadable = 0
            for record in page.modificationResultsByID.values.compactMap({ try? $0.get().record }) where record.recordType == CloudLink.recordType {
                guard let body = record["body"] as? Data else { continue }
                do {
                    documents.append(try SealedDocument.open(body, as: record.recordID.recordName, with: sealer))
                } catch SealError.unknownVersion, SealError.unknownSuite, SealError.refusedSuite, WireError.unsupported {
                    unreadable += 1
                } catch is SealError, is WireError {
                    // Damaged. No device can read it.
                }
            }
            let archived = try NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true)
            return VaultPage(documents: documents, unreadable: unreadable, token: archived, isLast: !page.moreComing)
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            return nil
        } catch let error as CKError where error.code == .changeTokenExpired && token != nil {
            return try await self.documents(of: key, since: nil)
        }
    }

    func delete(_ key: VaultKey.ID) async throws {
        _ = try await database.modifyRecordZones(saving: [], deleting: CloudZones(key).all)
    }
}
