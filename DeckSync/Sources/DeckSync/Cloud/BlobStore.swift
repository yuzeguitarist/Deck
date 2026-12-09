// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import Foundation
import os

/// Where the sealed parts of originals are: a zone of iCloud for one key. The tests keep them in memory.
protocol BlobStore: Sendable {
    /// What one name stands for never changes, so a second save of it may overwrite the first.
    func save(_ name: String, file: URL, suite: SuiteID) async throws
    /// The sealed part, or nil when it is not there.
    ///
    /// - Parameter progress: How much of it has come, from 0 to 1.
    func fetch(_ name: String, progress: @escaping @Sendable (Double) -> Void) async throws -> Data?
    /// One that is not there counts as deleted.
    func delete(_ names: [String]) async throws
    /// The suite of every part, or nil for one that is not there. Throws when one could not be looked up.
    func suites(of names: [String]) async throws -> [String: SuiteID?]
    /// When iCloud got each part that is there.
    func dates(of names: [String]) async throws -> [String: Date]
}

struct CloudBlobStore: BlobStore {
    let database: CKDatabase
    let zoneID: CKRecordZone.ID

    private func recordID(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zoneID) }

    func save(_ name: String, file: URL, suite: SuiteID) async throws {
        let record = CKRecord(recordType: "Blob", recordID: recordID(name))
        record["body"] = CKAsset(fileURL: file)
        // Says without a download whether it has to be sealed again.
        record["suite"] = Int(suite.rawValue)
        do {
            try await save(record)
        } catch let error as CKError where error.code == .zoneNotFound {
            _ = try await database.save(CKRecordZone(zoneID: zoneID))
            try await save(record)
        }
    }

    private func save(_ record: CKRecord) async throws {
        let (results, _) = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: .allKeys)
        _ = try results[record.recordID]?.get()
    }

    func fetch(_ name: String, progress: @escaping @Sendable (Double) -> Void) async throws -> Data? {
        let operation = CKFetchRecordsOperation(recordIDs: [recordID(name)])
        let record: CKRecord? = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let answer = OSAllocatedUnfairLock(initialState: false)
                let resume = { @Sendable (result: Result<CKRecord?, any Error>) in
                    guard answer.withLock({ wasGiven in
                        defer { wasGiven = true }
                        return !wasGiven
                    })
                    else { return }
                    continuation.resume(with: result)
                }
                operation.perRecordProgressBlock = { _, fraction in progress(fraction) }
                operation.perRecordResultBlock = { _, result in
                    switch result {
                    case .success(let record): resume(.success(record))
                    case .failure(let error as CKError) where error.code == .unknownItem || error.code == .zoneNotFound: resume(.success(nil))
                    case .failure(let error): resume(.failure(error))
                    }
                }
                operation.fetchRecordsResultBlock = { result in
                    switch result {
                    case .success: resume(.success(nil))
                    case .failure(let error as CKError) where error.code == .zoneNotFound: resume(.success(nil))
                    case .failure(let error): resume(.failure(error))
                    }
                }
                database.add(operation)
            }
        } onCancel: {
            operation.cancel()
        }
        guard let url = (record?["body"] as? CKAsset)?.fileURL else { return nil }
        return try Data(contentsOf: url, options: .mappedIfSafe)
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
            } catch let error as CKError where error.code == .zoneNotFound {
                for name in part { suites[name] = .some(nil) }
            }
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
                suites[name] = .some(nil)
            }
        }
        return suites
    }
}
