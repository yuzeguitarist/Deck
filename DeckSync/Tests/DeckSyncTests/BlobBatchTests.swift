// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import Foundation
import Testing

@testable import DeckSync

struct BlobBatchTests {
    private static func record(_ name: String) -> CKRecord {
        CKRecord(recordType: "Blob", recordID: CKRecord.ID(recordName: name, zoneID: CKRecordZone.ID(zoneName: "Blobs")))
    }

    private static func error(_ result: Result<Void, any Error>?) -> CKError? {
        guard case .failure(let error) = result else { return nil }
        return error as? CKError
    }

    @Test func onlyTheMissingZoneIsRetriedAndAnAbsentAnswerNeverCounts() async throws {
        let (a, b, c, d) = (Self.record("a"), Self.record("b"), Self.record("c"), Self.record("d"))
        var creations = 0
        var requests: [[CKRecord.ID]] = []
        let results = await CloudBlobStore.save([a, b, c, d]) {
            creations += 1
        } modify: { records in
            requests.append(records.map(\.recordID))
            if requests.count == 1 {
                return [a.recordID: .success(a), b.recordID: .failure(CKError(.zoneNotFound)), c.recordID: .failure(CKError(.quotaExceeded))]
            }
            return [b.recordID: .success(b)]
        }
        #expect(creations == 1)
        #expect(requests == [[a.recordID, b.recordID, c.recordID, d.recordID], [b.recordID]])
        try #require(results["a"]).get()
        try #require(results["b"]).get()
        #expect(Self.error(results["c"])?.code == .quotaExceeded)
        #expect(Self.error(results["d"])?.code == .internalError)
    }

    @Test func aMissingZoneIsCreatedOnlyOnceAndTheServerDelaySurvives() async {
        let (a, b) = (Self.record("a"), Self.record("b"))
        var creations = 0
        let results = await CloudBlobStore.save([a, b]) {
            creations += 1
        } modify: { _ in
            if creations == 0 { throw CKError(.zoneNotFound) }
            throw CKError(.partialFailure, userInfo: [CKPartialErrorsByItemIDKey: [
                a.recordID: CKError(.zoneNotFound), b.recordID: CKError(.requestRateLimited, userInfo: [CKErrorRetryAfterKey: 20.0]),
            ]])
        }
        #expect(creations == 1)
        #expect(Self.error(results["a"])?.code == .zoneNotFound)
        #expect(Self.error(results["b"])?.code == .requestRateLimited)
        #expect(Self.error(results["b"])?.retryAfterSeconds == 20)
    }

    /// The person deleted Deck's data in the settings of iCloud, and turned sync on again.
    @Test func aZoneThatThePersonDeletedIsMadeAgain() async throws {
        let a = Self.record("a")
        var creations = 0
        let results = await CloudBlobStore.save([a]) {
            creations += 1
        } modify: { _ in
            [a.recordID: creations == 0 ? .failure(CKError(.userDeletedZone)) : .success(a)]
        }
        #expect(creations == 1)
        try #require(results["a"]).get()
        #expect(try CloudBlobStore.suites(of: ["a"], by: ["a": .failure(CKError(.userDeletedZone))]).isEmpty)
    }

    @Test func aRefusedBatchConfirmsNothing() async {
        let results = await CloudBlobStore.save([Self.record("a"), Self.record("b")]) {
            Issue.record("Unexpected zone creation")
        } modify: { _ in
            throw CKError(.limitExceeded)
        }
        #expect(Self.error(results["a"])?.code == .limitExceeded)
        #expect(Self.error(results["b"])?.code == .limitExceeded)
    }

    /// Two copies of the same clip have independent names and outcomes. A reader still uses the single-part format.
    @Test func aBatchCanBeReadOneCopyAtATime() async throws {
        let store = MemoryBlobStore()
        let blobs = CloudBlobs(store: store, sealer: Sealer(key: VaultKey()))
        let a = Replica.Blob(id: "one", stamp: Stamp(time: 1, device: 2))
        let b = Replica.Blob(id: "one", stamp: Stamp(time: 2, device: 2))
        await store.failSaves([blobs.sealer.name(of: b, part: 0)])
        let data = Data(repeating: 3, count: 8192)
        let saved = await blobs.upload([a: data, b: Data([4])])
        #expect(await store.requests == [2])
        try #require(saved[a]).get()
        #expect(Self.error(saved[b])?.code == .serverRejectedRequest)
        #expect(try await blobs.part(0, of: a) == data)
        #expect(try await blobs.part(0, of: b) == nil)
    }

    @Test func cancelledWorkDoesNotBeginARequest() async throws {
        let store = MemoryBlobStore()
        let blobs = CloudBlobs(store: store, sealer: Sealer(key: VaultKey()))
        let copy = Replica.Blob(id: "one", stamp: .zero)
        let results = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await blobs.upload([copy: Data([1])])
        }.value
        let cancelled = try #require(results[copy])
        #expect(throws: CancellationError.self) { try cancelled.get() }
        #expect(await store.requests.isEmpty)
    }

    @Test func fetchedAssetBytesSurviveImmediateTempFileRemoval() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "DeckSyncTests \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "asset.bin")
        let payload = Data((0..<8192).map { UInt8($0 & 0xFF) })
        try payload.write(to: file)

        let fetched = try await CloudBlobStore.fetch { onRecord, onFinish in
            let record = Self.record("part0")
            record["body"] = CKAsset(fileURL: file)
            onRecord(.success(record))
            // Simulate CloudKit immediately purging its temporary asset cache when perRecordResultBlock returns.
            try? FileManager.default.removeItem(at: file)
            onFinish(.success(()))
        }
        #expect(fetched == payload)
        #expect(!FileManager.default.fileExists(atPath: file.path))

        // Unknown item, missing zone, and missing asset return nil; transient errors throw.
        for code in [CKError.Code.unknownItem, .zoneNotFound] {
            let missing = try await CloudBlobStore.fetch { onRecord, onFinish in
                onRecord(.failure(CKError(code)))
                onFinish(.success(()))
            }
            #expect(missing == nil)
        }
        let noAsset = try await CloudBlobStore.fetch { onRecord, onFinish in
            onRecord(.success(Self.record("empty")))
            onFinish(.success(()))
        }
        #expect(noAsset == nil)
        await #expect(throws: CKError.self) {
            _ = try await CloudBlobStore.fetch { onRecord, onFinish in
                onRecord(.failure(CKError(.serviceUnavailable)))
                onFinish(.failure(CKError(.serviceUnavailable)))
            }
        }
    }
}
