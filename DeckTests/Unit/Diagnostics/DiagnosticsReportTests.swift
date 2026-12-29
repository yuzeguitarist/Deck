// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Security
import Testing

@Suite("Daily diagnostics")
struct DiagnosticsReportTests {
    private let client = UUID()
    private let build = DiagnosticsReport.Environment(appVersion: "1.5.0", appBuild: "7", osVersion: "15.1.0", architecture: .arm64,
        access: .init(accessibility: .limited, inputMonitoring: false, historyEncryption: true))
    private let now = Date(timeIntervalSince1970: 1_798_100_000)

    @Test("An observed permissions change separates subsequent operations without changing the prior snapshot")
    func access() {
        var archive = DiagnosticsArchive(clientId: client, environment: build, at: now)
        archive.current.report.record(.historyKeyOriginal, .keychainInvalid, elapsed: .milliseconds(100))
        var changed = build
        changed.access = .init(accessibility: .granted, inputMonitoring: true, historyEncryption: false)
        archive.advance(at: now, environment: changed)
        archive.advance(at: now, environment: changed)
        archive.current.report.record(.inputTap, .success, elapsed: .milliseconds(1))
        #expect(archive.due(at: now).isEmpty)
        let due = archive.due(at: archive.current.end)
        #expect(due.map(\.environment.access) == [build.access, changed.access])
        #expect(due.map { $0.metrics.map(\.outcome) } == [[.keychainInvalid], [.success]])
        #expect(due.allSatisfy { $0.resources.interruptedRuns == 0 })
    }

    @Test("Only an invalid Keychain status means invalid Keychain. An unreadable item or refusal is separate")
    func status() {
        let cases: [(OSStatus, DiagnosticsReport.Outcome)] = [
            (errSecSuccess, .success), (errSecItemNotFound, .empty), (errSecUserCanceled, .cancelled),
            (errSecDecode, .itemDecodeFailed), (errSecAuthFailed, .authenticationFailed),
            (errSecInteractionNotAllowed, .interactionNotAllowed), (errSecInteractionRequired, .interactionRequired),
            (errSecNotAvailable, .keychainUnavailable), (errSecInvalidKeychain, .keychainInvalid),
            (errSecNoSuchKeychain, .keychainMissing), (errSecNoDefaultKeychain, .keychainMissing),
            (errSecMissingEntitlement, .missingEntitlement), (errSecDuplicateItem, .duplicateItem),
            (errSecUnimplemented, .unsupported), (OSStatus.random(in: 1...Int32.max), .failed)
        ]
        for (status, outcome) in cases { #expect(DiagnosticsReport.Outcome(keychain: status) == outcome) }
    }

    @Test("Preserves denominators, empty results and cancellations with mergeable millisecond ceilings")
    func distributions() throws {
        var report = DiagnosticsReport(clientId: client, day: "2026-12-01", environment: build)
        for delay in [0, 1, 2, 3, 4, 5, 8, 9] {
            report.record(.panelOpen, .success, elapsed: .milliseconds(delay))
        }
        report.record(.panelOpen, .success, elapsed: .microseconds(1_001))
        report.record(.panelOpen, .cancelled, elapsed: .seconds(1))
        report.record(.searchMixed, .empty, elapsed: .milliseconds(5))
        let rows = report.metrics
        #expect(rows.count == 3)
        #expect(rows.first { $0.operation == .panelOpen && $0.outcome == .success }?.bins == [2, 2, 2, 2, 1])
        #expect(rows.first { $0.outcome == .cancelled }?.bins.last == 1)
        #expect(rows.first { $0.outcome == .empty }?.bins == [0, 0, 0, 1])
        let data = try JSONEncoder().encode(report)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["schemaVersion", "clientId", "reportId", "day", "environment", "resources", "metrics", "issues"])
    }

    @Test("A retry after relaunch is the same sealed report. Acknowledging it leaves new samples alone")
    func retry() throws {
        var archive = DiagnosticsArchive(clientId: client, environment: build, at: now)
        archive.current.report.record(.historyWrite, .databaseFailed, elapsed: .milliseconds(12))
        let end = archive.current.end
        #expect(archive.due(at: end.addingTimeInterval(-1)).isEmpty)
        let sent = try #require(archive.due(at: end).first)
        archive.current.report.record(.historyWrite, .success, elapsed: .milliseconds(2))
        var restored = try JSONDecoder().decode(DiagnosticsArchive.self, from: JSONEncoder().encode(archive))
        restored.start(clientId: client, environment: build, at: end.addingTimeInterval(60))
        let retry = try #require(restored.due(at: end.addingTimeInterval(61)).first)
        #expect(sent == retry)
        #expect(retry.metrics.map(\.outcome) == [.databaseFailed])
        restored.acknowledge(sent.reportId)
        #expect(restored.due(at: end.addingTimeInterval(62)).isEmpty)
        #expect(restored.current.report.metrics.map(\.outcome) == [.success])
        #expect(restored.current.report.resources.interruptedRuns == 1)
    }

    @Test("An update does not move earlier operations into the new build or count a clean quit as an interruption")
    func builds() {
        let next = DiagnosticsReport.Environment(appVersion: "1.5.1", appBuild: "8", osVersion: "15.1.1", architecture: .x86_64, access: build.access)
        var archive = DiagnosticsArchive(clientId: client, environment: build, at: now)
        archive.current.report.record(.plugin, .timeout, elapsed: .seconds(2))
        archive.finish()
        archive.start(clientId: client, environment: next, at: now)
        #expect(archive.due(at: now).isEmpty)
        archive.current.report.record(.syncOpen, .success, elapsed: .seconds(1))
        let due = archive.due(at: archive.current.end)
        #expect(due.map(\.environment) == [build, next])
        #expect(due.map { $0.metrics.map(\.operation) } == [[.plugin], [.syncOpen]])
        #expect(due.map(\.resources.interruptedRuns) == [0, 0])
        #expect(archive.due(at: now.addingTimeInterval(9 * 86400)).allSatisfy { !due.contains($0) })
    }

    @Test("A new opt-in cannot inherit an old pending or active period")
    func replacement() {
        var archive = DiagnosticsArchive(clientId: client, environment: build, at: now)
        archive.advance(at: archive.current.end)
        archive.current.report.record(.aiReply, .networkFailed, elapsed: .seconds(1))
        let other = UUID()
        archive.start(clientId: other, environment: build, at: archive.current.end)
        #expect(archive.reports.map(\.clientId) == [other])
        #expect(archive.current.report.metrics.isEmpty)
        #expect(archive.current.report.resources.interruptedRuns == 0)
    }

    @Test("A late callback cannot recreate files or leak into a later session, even on the same path")
    func lifetime() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let file = dir.appending(path: "archive.json")
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = Diagnostics(file: file, clientId: client, environment: build)
        Diagnostics.current = first
        let late = try #require(Diagnostics.begin(.capture))
        Diagnostics.current = nil
        first.close(discard: true)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let second = Diagnostics(file: file, clientId: UUID(), environment: build)
        Diagnostics.current = second
        defer {
            Diagnostics.current = nil
            second.close(discard: true)
        }
        late.finish()
        #expect(await first.preview() == nil)
        let write = try #require(Diagnostics.begin(.historyWrite))
        DispatchQueue.concurrentPerform(iterations: 100) { _ in write.finish() }
        _ = Diagnostics.begin(.queuePaste)
        second.observe(pressure: .critical)
        let preview = try #require(await second.preview())
        let reports = try JSONDecoder().decode([DiagnosticsReport].self, from: Data(preview.utf8))
        let report = try #require(reports.first)
        #expect(report.metrics.map(\.operation) == [.historyWrite, .queuePaste])
        #expect(report.metrics.map(\.outcome) == [.success, .cancelled])
        #expect(report.metrics.map { $0.bins.reduce(0, +) } == [1, 1])
        #expect(report.resources.pressureCritical == 1)
        #expect(report.resources.samples >= 2)
    }

    @Test("Aggregated issues expose only fields allowed by the former sanitizer, without tail sampling")
    func issues() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let file = dir.appending(path: "archive.json")
        defer { try? FileManager.default.removeItem(at: dir) }
        let recorder = Diagnostics(file: file, clientId: client, environment: build)
        let location = "[\(now.ISO8601Format())] [ERROR] [Writer+Sync.swift:791] code=-260"
        let reference = DiagnosticsLogSanitizer.filterAndSanitizeLines(location, from: now, to: now)
        let repetitions = Int.random(in: 300...900)
        for _ in 0..<repetitions {
            recorder.issue(level: .error, file: "Deck/Writer+Sync.swift", line: 791, code: -260)
        }
        recorder.issue(level: .warning, file: "Deck/Writer+Sync.swift", line: 791, code: nil)
        recorder.close(discard: false)
        let saved = try JSONDecoder().decode(DiagnosticsArchive.self, from: Data(contentsOf: file))
        #expect(saved.current.report.issues.count == 2)
        let issue = try #require(saved.current.report.issues.first)
        #expect(issue.count == repetitions)
        let code = try #require(issue.code)
        #expect(reference.lines == ["[\(now.ISO8601Format())] [\(issue.level.rawValue)] [\(issue.source):\(issue.line)] code=\(code)"])
    }

    @Test("All metric dimensions and random durations preserve their exact count and upper bound")
    func roundTrip() throws {
        var report = DiagnosticsReport(clientId: client, day: "2026-12-01", environment: build)
        for operation in DiagnosticsReport.Operation.allCases {
            for outcome in DiagnosticsReport.Outcome.allCases {
                let elapsed = Int.random(in: 1...86_400_000_000)
                report.record(operation, outcome, elapsed: .microseconds(elapsed))
                let row = try #require(report.metrics.last)
                let upper = 1000 << (row.bins.count - 1)
                #expect(elapsed <= upper && (row.bins.count == 1 || elapsed > upper / 2))
                #expect(row.bins.reduce(0, +) == 1)
            }
        }
        let encoded = try JSONEncoder().encode(report)
        #expect(try JSONDecoder().decode(DiagnosticsReport.self, from: encoded) == report)
    }
}
