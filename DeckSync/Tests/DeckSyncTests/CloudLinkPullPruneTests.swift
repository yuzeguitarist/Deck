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

    @Test func aBriefDisconnectRetriesOnlyTheInterruptedPageAfterTheServersDelay() async throws {
        let replica = try Replica(path: ":memory:", device: 1)
        let sealer = Sealer(key: VaultKey())
        let first = Data([1]), second = Data([2])
        var asked: [Data?] = []
        var failed = ContinuousClock.now
        try await CloudLink.pullPages(
            in: zoneID, replica: replica, sealer: sealer, logger: logger, decodeToken: { $0 },
            fetch: { token in
                asked.append(token)
                if asked.count == 1 { return .init(modifications: [:], deletions: [], token: first, moreComing: true) }
                if asked.count == 2 {
                    failed = .now
                    return try await CloudLink.ZonePage.read {
                        throw CKError(.networkFailure, userInfo: [CKErrorRetryAfterKey: 0.05])
                    }
                }
                #expect(failed.duration(to: .now) >= .milliseconds(50))
                return try await CloudLink.ZonePage.read {
                    .init(modifications: [:], deletions: [], token: second, moreComing: false)
                }
            })
        #expect(asked == [nil, first, first])
        #expect(try await replica.state(CloudLink.StateKey.token) == second)
    }

    @Test(arguments: [CKError.Code.networkFailure, .networkUnavailable, .requestRateLimited, .notAuthenticated])
    func onlyOneTransientPageIsRetried(_ code: CKError.Code) async throws {
        let replica = try Replica(path: ":memory:", device: 1)
        let sealer = Sealer(key: VaultKey())
        try await replica.setState(CloudLink.StateKey.token, Data([1]))
        var calls = 0
        await #expect(throws: CKError.self) {
            try await CloudLink.pullPages(
                in: zoneID, replica: replica, sealer: sealer, logger: logger, decodeToken: { $0 },
                fetch: { _ in
                    calls += 1
                    throw CKError(code, userInfo: [CKErrorRetryAfterKey: 0.01])
                })
        }
        #expect(calls == (code == .networkFailure ? 2 : 1))
        #expect(try await replica.state(CloudLink.StateKey.token) == Data([1]))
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

    @Test func pushesDuringAFetchShareOneFollowingFetch() async throws {
        actor Gate {
            var requests = 0
            var resume: CheckedContinuation<Void, Never>?
            func fetch() async -> Bool {
                requests += 1
                if requests == 1 { await withCheckedContinuation { resume = $0 } }
                return !Task.isCancelled
            }
            func open() { resume?.resume(); resume = nil }
        }
        let queue = CloudLink.PullQueue()
        let gate = Gate()
        let first = Task { await queue.run { await gate.fetch() } }
        try #require(try await eventually { await gate.requests == 1 })
        let foreground = Task { await queue.run(joiningCurrent: true) { false } }
        try #require(try await eventually { await queue.waiterCount == 2 })
        let followers = (1...20).map { _ in Task { await queue.run { await gate.fetch() } } }
        try #require(try await eventually { await queue.waiterCount == followers.count + 2 })
        followers[1].cancel()
        await gate.open()
        #expect(await first.value)
        #expect(await foreground.value)
        for (index, task) in followers.enumerated() { #expect(await task.value == (index != 1)) }
        #expect(await gate.requests == 2)
        #expect(await queue.run { await gate.fetch() })
        #expect(await gate.requests == 3)
    }

    @Test func aCancelledReadDoesNotBlockTheFirstPullAfterRecovery() async throws {
        let queue = CloudLink.PullQueue()
        let (ready, signal) = AsyncStream.makeStream(of: Void.self)
        // A server can outlive the task that was waiting for its page.
        let late = Task {
            try await Task.sleep(for: .seconds(2))
            return CloudLink.ZonePage(modifications: [:], deletions: [], token: Data([1]), moreComing: false)
        }
        defer { late.cancel() }
        let first = Task {
            await queue.run {
                let page = try? await CloudLink.ZonePage.read {
                    signal.yield()
                    return try await late.value
                }
                if page != nil { Issue.record("A cancelled read handed off its page") }
                return false
            }
        }
        _ = await ready.first { _ in true }
        await queue.cancelAll()
        let start = ContinuousClock.now
        #expect(await !first.value)
        #expect(await queue.run { true })
        #expect(start.duration(to: .now) < .seconds(1))
    }

    @Test func shutdownReleasesEveryWaiterWithoutRunningAQueuedPullInAnotherSession() async throws {
        let queue = CloudLink.PullQueue()
        let first = Task {
            await queue.run {
                try? await Task.sleep(for: .seconds(5))
                return true
            }
        }
        try #require(try await eventually { await queue.waiterCount == 1 })
        let following = Task { await queue.run { Issue.record("Ran a stale fetch"); return true } }
        try #require(try await eventually { await queue.waiterCount == 2 })
        await queue.cancelAll()
        #expect(await !first.value)
        #expect(await !following.value)
        #expect(await queue.run { true })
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

    private func unsupportedPicture(for key: DocumentKey, sealer: Sealer) throws -> CKRecord {
        let content = Clip.Content(kind: .image, type: "public.png", text: "", blob: .init(size: CloudBlobs.sizeLimit + 1))
        var document = Document()
        document.set(Clip.Field.content, to: content.encoded(), at: Stamp(time: 1, device: 2))
        return try record(for: key, document: document, sealer: sealer)
    }

    @Test(arguments: [false, true])
    func aPullParksUnsupportedLayoutsBeforeAdvancingTheToken(incremental: Bool) async throws {
        let replica = try Replica(path: ":memory:", device: 1)
        let sealer = Sealer(key: VaultKey())
        try await replica.adopt(sealer)
        if incremental { try await replica.setState(CloudLink.StateKey.token, Data([1])) }
        let picture = DocumentKey(.clip, "picture"), text = DocumentKey(.clip, "text")
        let unsupported = try unsupportedPicture(for: picture, sealer: sealer)
        let supported = try record(for: text, document: try await makeDocument(text: "text", at: Date(), device: 2), sealer: sealer)
        try await CloudLink.pullPages(
            in: zoneID, replica: replica, sealer: sealer, logger: logger, decodeToken: { $0 },
            fetch: { _ in
                .init(modifications: [unsupported.recordID: .success(unsupported), supported.recordID: .success(supported)],
                      deletions: [], token: Data([2]), moreComing: false)
            })
        #expect(try await replica.state(CloudLink.StateKey.token) == Data([2]))
        #expect(try await replica.document(picture) == nil)
        #expect(try await replica.document(text)?.isAlive == true)
        let parked = try #require(try await replica.parked().first { $0.name == unsupported.recordID.recordName })
        #expect(parked.body == unsupported["body"] as? Data)
        #expect(CKRecord(systemFields: parked.base)?.recordID == unsupported.recordID)
    }

    @Test func reopeningAnUnsupportedLayoutKeepsTheParkedRecord() async throws {
        let replica = try Replica(path: ":memory:", device: 1)
        let sealer = Sealer(key: VaultKey())
        try await replica.adopt(sealer)
        let key = DocumentKey(.clip, "picture")
        let record = try unsupportedPicture(for: key, sealer: sealer)
        let body = try #require(record["body"] as? Data)
        let base = record.systemFields
        try await replica.park(record.recordID.recordName, body: body, base: base)
        try await CloudLink.openParked(with: sealer, in: replica)
        #expect(try await replica.document(key) == nil)
        let retained = try #require(try await replica.parked().first)
        #expect(retained.name == record.recordID.recordName && retained.body == body && retained.base == base)
    }

    /// A revived record that looks >24h in the future on a behind-clock device is parked instead of dropped,
    /// excluded from `prune()` so the live iCloud record is never deleted, and replayed once the clock catches up.
    @Test func futureRevivedRecordIsParkedNeverPrunedAndRecoversAfterClockCatchUp() async throws {
        let sealer = Sealer(key: VaultKey())
        let replica = try Replica(path: ":memory:", device: 1)
        try await replica.adopt(sealer)

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let expiredDate = now.addingTimeInterval(-120 * 86_400)
        let key = DocumentKey(.clip, "revived")
        try await replica.edit(at: expiredDate) { editor in
            try editor.set(key, Document.content, to: Data("old".utf8), again: true)
            try editor.delete(key)
        }
        let name = sealer.name(of: key)
        try await replica.confirm(try #require(try await replica.outgoing(name)), base: Data([1]))

        // Another device (48 hours ahead of this device's lagging clock) revives the same clip.
        let realNow = now.addingTimeInterval(48 * 3600)
        let other = try Replica(path: ":memory:", device: 2)
        try await other.edit(at: realNow) { try $0.set(key, Document.content, to: Data("revived".utf8), again: true) }
        let revivedDoc = try #require(try await other.document(key))
        let revivedRecord = try record(for: key, document: revivedDoc, sealer: sealer)

        try await CloudLink.pullPages(
            in: zoneID, replica: replica, sealer: sealer, logger: logger, now: now,
            decodeToken: { $0 },
            fetch: { _ in
                CloudLink.ZonePage(
                    modifications: [revivedRecord.recordID: .success(revivedRecord)],
                    deletions: [], token: Data("tok-revived".utf8), moreComing: false)
            })

        // Record is parked rather than applied; local tombstone stays, and token advances.
        #expect(try await replica.parked().map(\.name) == [name])
        #expect(try await replica.document(key)?.isAlive == false)
        #expect(try await replica.state(CloudLink.StateKey.token) == Data("tok-revived".utf8))

        // Prune must NOT delete the live iCloud record while a parked server version exists.
        var deleteCalled = false
        try await CloudLink.prune(
            replica: replica, inFlight: { [] }, now: now,
            delete: { _ in
                deleteCalled = true
                return [:]
            })
        #expect(!deleteCalled)

        // Once this device's clock catches up, `openParked` replays and unparks the revived clip.
        try await CloudLink.openParked(with: sealer, in: replica, now: realNow)
        #expect(try await replica.parked().isEmpty)
        #expect(try await replica.document(key)?.isAlive == true)
        #expect(try await replica.document(key)?[Document.content] == Data("revived".utf8))

        // If `isCurrent()` turns false before merging a parked record (e.g. after key rotation), `openParked` aborts.
        let key2 = DocumentKey(.clip, "stale-parked")
        let doc2 = try await makeDocument(text: "stale", at: realNow, device: 2)
        let name2 = sealer.name(of: key2)
        let body2 = try SealedDocument.seal(key2, doc2, as: name2, with: sealer)
        try await replica.park(name2, body: body2, base: Data([2]))
        try await CloudLink.openParked(with: sealer, in: replica, now: realNow, isCurrent: { false })
        #expect(try await replica.parked().map(\.name) == [name2])
        #expect(try await replica.document(key2) == nil)

        // Parking bumps `base_revision` so a stale in-flight conflict `resolve` cannot overwrite or erase a parked version,
        // and `unpark(ifBodyEquals:)` preserves a newer parked body.
        let key3 = DocumentKey(.clip, "conflict-then-park")
        try await replica.edit(at: now) { try $0.set(key3, Document.content, to: Data("local".utf8), again: true) }
        let name3 = sealer.name(of: key3)
        let flight = try #require(try await replica.outgoing(name3))
        let newerBody = Data([9, 0, 1])
        try await replica.park(name3, body: newerBody, base: Data([5]))
        let staleServer = try await makeDocument(text: "older-server", at: now.addingTimeInterval(1), device: 2)
        let resolved = try await replica.resolve(
            flight, with: .init(name: name3, key: key3, document: staleServer, base: Data([4])), now: now)
        #expect(resolved.isEmpty)
        #expect(try await replica.parked().first(where: { $0.name == name3 })?.body == newerBody)
        try await replica.unpark(name3, ifBodyEquals: Data([1, 2, 3]))
        #expect(try await replica.parked().first(where: { $0.name == name3 })?.body == newerBody)
        try await replica.unpark(name3, ifBodyEquals: newerBody)
        #expect(try await replica.parked().first(where: { $0.name == name3 }) == nil)
    }
}
