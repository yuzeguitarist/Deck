// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import Foundation
import os

/// Where the sealed parts of originals are: a zone of iCloud for one key. The tests keep them in memory.
protocol BlobStore: Sendable {
    /// What one name stands for never changes, so a second save of it may overwrite the first.
    func save(_ name: String, file: URL, suite: SuiteID) async throws
    /// Independent saves. A failure of one original leaves the others in place.
    func save(_ files: [String: URL], suite: SuiteID) async throws -> [String: Result<Void, any Error>]
    /// The sealed part, or nil when it is not there.
    ///
    /// - Parameter progress: How much of it has come, from 0 to 1.
    func fetch(_ name: String, progress: @escaping @Sendable (Double) -> Void) async throws -> Data?
    /// One that is not there counts as deleted.
    func delete(_ names: [String]) async throws
    /// Only records that exist. A nil suite means a record without a usable suite field. Lookup failures throw.
    func suites(of names: [String]) async throws -> [String: SuiteID?]
    /// When iCloud got each part that is there.
    func dates(of names: [String]) async throws -> [String: Date]
}

struct CloudBlobStore: BlobStore {
    let database: CKDatabase
    let zoneID: CKRecordZone.ID

    private func recordID(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zoneID) }

    func save(_ name: String, file: URL, suite: SuiteID) async throws {
        guard let result = try await save([name: file], suite: suite)[name] else { throw CKError(.internalError) }
        try result.get()
    }

    func save(_ files: [String: URL], suite: SuiteID) async throws -> [String: Result<Void, any Error>] {
        let records = files.map { name, file in
            let record = CKRecord(recordType: "Blob", recordID: recordID(name))
            record["body"] = CKAsset(fileURL: file)
            // Says without a download whether it has to be sealed again.
            record["suite"] = Int(suite.rawValue)
            return record
        }
        return await Self.save(records) {
            _ = try await database.save(CKRecordZone(zoneID: zoneID))
        } modify: { records in
            try await database.modifyRecords(saving: records, deleting: [], savePolicy: .allKeys, atomically: false).saveResults
        }
    }

    /// The first upload may need to create the zone. Retry only the records that got that answer, once.
    static func save(
        _ records: [CKRecord], createZone: () async throws -> Void,
        modify: ([CKRecord]) async throws -> [CKRecord.ID: Result<CKRecord, any Error>]
    ) async -> [String: Result<Void, any Error>] {
        var results: [String: Result<Void, any Error>] = [:]
        var pending = records
        for attempt in 0...1 where !pending.isEmpty {
            do {
                try Task.checkCancellation()
                if attempt == 1 {
                    try await createZone()
                    try Task.checkCancellation()
                }
                let saved = try await modify(pending)
                for record in pending {
                    let id = record.recordID
                    results[id.recordName] = saved[id]?.map { _ in () } ?? .failure(CKError(.internalError))
                }
            } catch {
                let failures = (error as? CKError)?.partialErrorsByItemID
                for record in pending {
                    results[record.recordID.recordName] = .failure(failures?[record.recordID] ?? error)
                }
            }
            pending = pending.filter {
                if case .failure(let error as CKError) = results[$0.recordID.recordName] { return error.code == .zoneNotFound }
                return false
            }
        }
        return results
    }

    func fetch(_ name: String, progress: @escaping @Sendable (Double) -> Void) async throws -> Data? {
        let operation = CKFetchRecordsOperation(recordIDs: [recordID(name)])
        return try await Self.fetch(run: { onRecord, onFinish in
            operation.perRecordProgressBlock = { _, fraction in progress(fraction) }
            operation.perRecordResultBlock = { _, result in onRecord(result) }
            operation.fetchRecordsResultBlock = onFinish
            database.add(operation)
        }, onCancel: {
            operation.cancel()
        })
    }

    /// Reads the fetched asset immediately inside `onRecord`, before CloudKit can purge its backing file.
    static func fetch(
        run: (
            _ onRecord: @escaping @Sendable (Result<CKRecord, any Error>) -> Void,
            _ onFinish: @escaping @Sendable (Result<Void, any Error>) -> Void
        ) -> Void,
        onCancel: @escaping @Sendable () -> Void = {}
    ) async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let answer = OSAllocatedUnfairLock(initialState: false)
                let resume = { @Sendable (result: Result<Data?, any Error>) in
                    guard answer.withLock({ wasGiven in
                        defer { wasGiven = true }
                        return !wasGiven
                    })
                    else { return }
                    continuation.resume(with: result)
                }
                run({ result in
                    switch result {
                    case .success(let record): resume(Result { try Self.readAsset(from: record) })
                    case .failure(let error as CKError) where error.code == .unknownItem || error.code == .zoneNotFound: resume(.success(nil))
                    case .failure(let error): resume(.failure(error))
                    }
                }, { result in
                    switch result {
                    case .success: resume(.success(nil))
                    case .failure(let error as CKError) where error.code == .zoneNotFound: resume(.success(nil))
                    case .failure(let error): resume(.failure(error))
                    }
                })
            }
        } onCancel: {
            onCancel()
        }
    }

    /// Copies the asset bytes out of CloudKit's temporary file while the fetch callback still owns it.
    static func readAsset(from record: CKRecord) throws -> Data? {
        guard let url = (record["body"] as? CKAsset)?.fileURL else { return nil }
        return try Data(contentsOf: url)
    }

    func delete(_ names: [String]) async throws {
        for start in stride(from: 0, to: names.count, by: 200) {
            let ids = names[start..<min(start + 200, names.count)].map(recordID)
            do {
                let (_, results) = try await database.modifyRecords(saving: [], deleting: ids, atomically: false)
                for result in results.values {
                    if case .failure(let error as CKError) = result, error.code != .unknownItem, error.code != .zoneNotFound { throw error }
                }
            } catch let error as CKError where error.code == .zoneNotFound {
                return
            }
        }
    }

    func suites(of names: [String]) async throws -> [String: SuiteID?] {
        var suites: [String: SuiteID?] = [:]
        for start in stride(from: 0, to: names.count, by: 200) {
            let part = Array(names[start..<min(start + 200, names.count)])
            do {
                let results = try await database.records(for: part.map(recordID), desiredKeys: ["suite"])
                suites.merge(try Self.suites(of: part, by: Dictionary(uniqueKeysWithValues: results.map { ($0.key.recordName, $0.value) }))) { $1 }
            } catch let error as CKError where error.code == .zoneNotFound { continue }
        }
        return suites
    }

    func dates(of names: [String]) async throws -> [String: Date] {
        var dates: [String: Date] = [:]
        for start in stride(from: 0, to: names.count, by: 200) {
            let part = names[start..<min(start + 200, names.count)]
            do {
                // Without fields: only what iCloud keeps about a record.
                for (id, result) in try await database.records(for: part.map(recordID), desiredKeys: []) {
                    if let date = try? result.get().modificationDate { dates[id.recordName] = date }
                }
            } catch let error as CKError where error.code == .zoneNotFound {
                return dates
            }
        }
        return dates
    }

    /// Throws when a record could not be looked up, since it may be missing as well. Then the search is not
    /// over and starts again later.
    static func suites(of names: [String], by results: [String: Result<CKRecord, any Error>]) throws -> [String: SuiteID?] {
        var suites: [String: SuiteID?] = [:]
        for name in names {
            guard let result = results[name] else { throw CKError(.internalError) }
            do {
                let suite = try result.get()["suite"] as? Int
                suites[name] = .some(suite.flatMap { UInt16(exactly: $0) }.map { SuiteID(rawValue: $0) })
            } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
                continue
            }
        }
        return suites
    }
}
