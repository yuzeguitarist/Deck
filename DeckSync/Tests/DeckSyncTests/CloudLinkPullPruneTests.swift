// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import Foundation
import OSLog
import Testing

@testable import DeckSync

/// Tests for `CloudLink` incremental/full pull reconciliation, per-record fetch errors, and tombstone pruning.
struct CloudLinkPullPruneTests {
    private let zoneID = CKRecordZone.ID(zoneName: "Documents")
    private let logger = Logger(subsystem: "com.yuzeguitar.Deck", category: "test")

    private func record(for key: DocumentKey, document: Document, sealer: Sealer) throws -> CKRecord {
        let name = sealer.name(of: key)
        let record = CKRecord(recordType: CloudLink.recordType, recordID: CKRecord.ID(recordName: name, zoneID: zoneID))
        record["body"] = try SealedDocument.seal(key, document, as: name, with: sealer)
        return record
    }

    private func makeDocument(text: String, at date: Date, device: UInt64 = 1) async throws -> Document {
        let tmp = try Replica(path: ":memory:", device: device)
        let key = DocumentKey(.clip, text)
        try await tmp.edit(at: date) { try $0.set(key, Document.content, to: Data(text.utf8), again: true) }
        return try #require(try await tmp.document(key))
    }

    @Test func expiredTokenRetriesImmediatelyAndReconcilesPrunedRecordsAcrossPages() async throws {
        let sealer = Sealer(key: VaultKey())
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(sealer)

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let oldDate = now.addingTimeInterval(-120 * 86_400)
        let recentDate = now.addingTimeInterval(-2 * 86_400)

        let prunedKey = DocumentKey(.clip, "pruned-old")
        let keptKey = DocumentKey(.clip, "still-on-server")
        let recentMissingKey = DocumentKey(.clip, "recent-missing")
        let parkedName = "parked-pruned"

        try await replica.edit(at: oldDate) { editor in
            try editor.set(prunedKey, Document.content, to: Data("old".utf8), again: true)
            try editor.set(keptKey, Document.content, to: Data("kept".utf8), again: true)
        }
        try await replica.edit(at: recentDate) { editor in
            try editor.set(recentMissingKey, Document.content, to: Data("recent".utf8), again: true)
        }
        for name in try await replica.unsentNames() {
            try await replica.confirm(try #require(try await replica.outgoing(name)), base: Data([1]))
        }
        try await replica.park(parkedName, body: Data([9, 0, 1]), base: Data([1]))
        try await replica.setState(CloudLink.StateKey.token, Data("expired-token".utf8))

        let keptDoc = try #require(try await replica.document(keptKey))
        let newKey = DocumentKey(.clip, "brand-new")
        let newDoc = try await makeDocument(text: "brand-new", at: recentDate, device: 2)
        let keptRecord = try record(for: keptKey, document: keptDoc, sealer: sealer)
        let newRecord = try record(for: newKey, document: newDoc, sealer: sealer)

        var seenTokens: [Data?] = []
        try await CloudLink.pullPages(
            in: zoneID, replica: replica, sealer: sealer, logger: logger, now: now,
            decodeToken: { $0 },
            fetch: { token in
                seenTokens.append(token)
                if token == Data("expired-token".utf8) {
                    throw CKError(.changeTokenExpired)
                }
                if token == nil {
                    // Page 1 of full fetch: returns only `newRecord`, moreComing = true.
                    return CloudLink.ZonePage(
                        modifications: [newRecord.recordID: .success(newRecord)],
                        deletions: [], token: Data("page-1".utf8), moreComing: true)
                }
                // Page 2 of full fetch: returns `keptRecord`, moreComing = false.
                // Token must not have been persisted prematurely after page 1.
                #expect(try await replica.state(CloudLink.StateKey.token) == nil)
                return CloudLink.ZonePage(
                    modifications: [keptRecord.recordID: .success(keptRecord)],
                    deletions: [], token: Data("final-token".utf8), moreComing: false)
            })

        #expect(seenTokens == [Data("expired-token".utf8), nil, Data("page-1".utf8)])
        #expect(try await replica.state(CloudLink.StateKey.token) == Data("final-token".utf8))
        // Old pruned record is buried; parked deleted record is removed.
        #expect(try await replica.document(prunedKey) == nil)
        #expect(try await replica.goneIDs(.clip).contains("pruned-old"))
        #expect(try await replica.parked().isEmpty)
        // Record present on page 2 survives.
        #expect(try await replica.document(keptKey)?.isAlive == true)
        // New record from page 1 arrived.
        #expect(try await replica.document(newKey)?.isAlive == true)
        // Recent record missing from server stays alive and is queued to re-upload (`RecentStays`).
        #expect(try await replica.document(recentMissingKey)?.isAlive == true)
        #expect(try await replica.unsentNames().contains(sealer.name(of: recentMissingKey)))
    }

    @Test func concurrentlyConfirmedRecordDuringFullFetchIsNotMarkedGone() async throws {
        let sealer = Sealer(key: VaultKey())
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(sealer)

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let oldDate = now.addingTimeInterval(-120 * 86_400)
        let concurrentKey = DocumentKey(.clip, "concurrent-old")
        // Unsent local record before full fetch starts (`base == nil`).
        try await replica.edit(at: oldDate) { try $0.set(concurrentKey, Document.content, to: Data("x".utf8), again: true) }
        let concurrentName = sealer.name(of: concurrentKey)

        try await CloudLink.pullPages(
            in: zoneID, replica: replica, sealer: sealer, logger: logger, now: now,
            decodeToken: { $0 },
            fetch: { _ in
                // Simulate CKSyncEngine confirming the record while the full fetch is in flight.
                if let outgoing = try await replica.outgoing(concurrentName) {
                    try await replica.confirm(outgoing, base: Data([7]))
                }
                return CloudLink.ZonePage(modifications: [:], deletions: [], token: Data("tok".utf8), moreComing: false)
            })

        // Must NOT be marked gone because it was not in `expected` when the full fetch began.
        #expect(try await replica.document(concurrentKey)?.isAlive == true)
        #expect(try await replica.goneIDs(.clip).isEmpty)
    }

    @Test func transientPerRecordErrorDoesNotAdvanceChangeTokenWhileUnknownItemAndMalformedBodyDoNotWedge() async throws {
        let sealer = Sealer(key: VaultKey())
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(sealer)
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let initialToken = Data("tok-0".utf8)
        try await replica.setState(CloudLink.StateKey.token, initialToken)

        let key = DocumentKey(.clip, "good")
        let doc = try await makeDocument(text: "good", at: now, device: 2)
        let goodRecord = try record(for: key, document: doc, sealer: sealer)
        let failedID = CKRecord.ID(recordName: "transient-fail", zoneID: zoneID)

        // 1) Transient per-record failure throws and leaves saved token untouched.
        await #expect(throws: CKError.self) {
            try await CloudLink.pullPages(
                in: zoneID, replica: replica, sealer: sealer, logger: logger, now: now,
                decodeToken: { $0 },
                fetch: { _ in
                    CloudLink.ZonePage(
                        modifications: [
                            goodRecord.recordID: .success(goodRecord),
                            failedID: .failure(CKError(.serviceUnavailable)),
                        ],
                        deletions: [], token: Data("tok-1".utf8), moreComing: false)
                })
        }
        #expect(try await replica.state(CloudLink.StateKey.token) == initialToken)

        // 2) `.unknownItem` and a malformed record missing `"body"` do not block absorbing valid sibling records.
        let unknownID = CKRecord.ID(recordName: "already-deleted", zoneID: zoneID)
        let bodyless = CKRecord(recordType: CloudLink.recordType, recordID: CKRecord.ID(recordName: "no-body", zoneID: zoneID))
        try await CloudLink.pullPages(
            in: zoneID, replica: replica, sealer: sealer, logger: logger, now: now,
            decodeToken: { $0 },
            fetch: { _ in
                CloudLink.ZonePage(
                    modifications: [
                        goodRecord.recordID: .success(goodRecord),
                        unknownID: .failure(CKError(.unknownItem)),
                        bodyless.recordID: .success(bodyless),
                    ],
                    deletions: [], token: Data("tok-2".utf8), moreComing: false)
            })
        #expect(try await replica.state(CloudLink.StateKey.token) == Data("tok-2".utf8))
        #expect(try await replica.document(key)?.isAlive == true)
    }

    @Test func pruneSkipsInFlightRecordsAndHandlesPartialResultsNonAtomically() async throws {
        let sealer = Sealer(key: VaultKey())
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(sealer)

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let expiredDate = now.addingTimeInterval(-120 * 86_400)
        let ids = ["in-flight", "deleted-ok", "already-gone", "transient-err"]
        for id in ids {
            let key = DocumentKey(.clip, id)
            try await replica.edit(at: expiredDate) { editor in
                try editor.set(key, Document.content, to: Data(id.utf8), again: true)
                try editor.delete(key)
            }
        }
        for name in try await replica.unsentNames() {
            try await replica.confirm(try #require(try await replica.outgoing(name)), base: Data([1]))
        }

        let names = Dictionary(uniqueKeysWithValues: ids.map { ($0, sealer.name(of: DocumentKey(.clip, $0))) })
        var askedToDelete: Set<String> = []
        await #expect(throws: CKError.self) {
            try await CloudLink.prune(
                replica: replica, inFlight: { [names["in-flight"]!] }, now: now,
                delete: { requested in
                    askedToDelete = Set(requested)
                    return [
                        names["deleted-ok"]!: .success(()),
                        names["already-gone"]!: .failure(CKError(.unknownItem)),
                        names["transient-err"]!: .failure(CKError(.serviceUnavailable)),
                    ]
                })
        }

        // In-flight tombstone was never requested for deletion.
        #expect(!askedToDelete.contains(names["in-flight"]!))
        #expect(askedToDelete == [names["deleted-ok"]!, names["already-gone"]!, names["transient-err"]!])
        // Confirmed delete and `.unknownItem` are both buried; in-flight and transient failure remain.
        #expect(try await replica.document(DocumentKey(.clip, "deleted-ok")) == nil)
        #expect(try await replica.document(DocumentKey(.clip, "already-gone")) == nil)
        #expect(try await replica.document(DocumentKey(.clip, "in-flight")) != nil)
        #expect(try await replica.document(DocumentKey(.clip, "transient-err")) != nil)
    }

    @Test func pruneRejectsMissingResultEntriesAndAbortsWhenNoLongerCurrent() async throws {
        let sealer = Sealer(key: VaultKey())
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(sealer)

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let expiredDate = now.addingTimeInterval(-120 * 86_400)
        let key = DocumentKey(.clip, "missing-result")
        try await replica.edit(at: expiredDate) { editor in
            try editor.set(key, Document.content, to: Data("x".utf8), again: true)
            try editor.delete(key)
        }
        let name = sealer.name(of: key)
        try await replica.confirm(try #require(try await replica.outgoing(name)), base: Data([1]))

        // 1) A missing entry in CloudKit's result dictionary must throw instead of succeeding silently.
        await #expect(throws: CKError.self) {
            try await CloudLink.prune(
                replica: replica, inFlight: { [] }, now: now,
                delete: { _ in [:] })
        }
        #expect(try await replica.document(key) != nil)

        // 2) Becoming stale before `delete` prevents any server deletion.
        var deleteCalled = false
        try await CloudLink.prune(
            replica: replica, inFlight: { [] }, isCurrent: { false }, now: now,
            delete: { _ in
                deleteCalled = true
                return [:]
            })
        #expect(!deleteCalled)

        // 3) Becoming stale while `delete` is in flight prevents burying the local replica row.
        var current = true
        try await CloudLink.prune(
            replica: replica, inFlight: { [] }, isCurrent: { current }, now: now,
            delete: { requested in
                current = false
                return Dictionary(uniqueKeysWithValues: requested.map { ($0, .success(())) })
            })
        #expect(try await replica.document(key) != nil)
    }

    @Test func pullQueueSerializesOverlappingPullsSoExpiredRetryCannotClobberNewerToken() async throws {
        let sealer = Sealer(key: VaultKey())
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(sealer)
        try await replica.setState(CloudLink.StateKey.token, Data("expired".utf8))

        let queue = CloudLink.PullQueue()
        actor Log {
            var events: [String] = []
            func record(_ event: String) { events.append(event) }
        }
        let log = Log()
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let first = Task {
            await queue.run {
                do {
                    try await CloudLink.pullPages(
                        in: zoneID, replica: replica, sealer: sealer, logger: logger, now: now,
                        decodeToken: { $0 },
                        fetch: { token in
                            if token == Data("expired".utf8) {
                                await log.record("p1-expired")
                                try await Task.sleep(for: .milliseconds(40))
                                throw CKError(.changeTokenExpired)
                            }
                            await log.record("p1-full")
                            return CloudLink.ZonePage(modifications: [:], deletions: [], token: Data("tok-1".utf8), moreComing: false)
                        })
                    return true
                } catch { return false }
            }
        }
        // Let pull 1 enter its expired fetch before starting pull 2.
        try await Task.sleep(for: .milliseconds(10))
        let second = Task {
            await queue.run {
                do {
                    try await CloudLink.pullPages(
                        in: zoneID, replica: replica, sealer: sealer, logger: logger, now: now,
                        decodeToken: { $0 },
                        fetch: { token in
                            let label = token.map { String(decoding: $0, as: UTF8.self) } ?? "nil"
                            await log.record("p2-\(label)")
                            return CloudLink.ZonePage(modifications: [:], deletions: [], token: Data("tok-2".utf8), moreComing: false)
                        })
                    return true
                } catch { return false }
            }
        }

        let (ok1, ok2) = await (first.value, second.value)
        #expect(ok1 && ok2)
        // Pull 2 must start strictly after pull 1 committed `tok-1`, never racing with `expired` or `nil`.
        #expect(await log.events == ["p1-expired", "p1-full", "p2-tok-1"])
        #expect(try await replica.state(CloudLink.StateKey.token) == Data("tok-2".utf8))
    }
}
