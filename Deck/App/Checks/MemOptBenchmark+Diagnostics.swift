// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

extension MemOptBenchmark {
    /// Real capture, insert, search, paste and logger. Uses a named pasteboard and no network service.
    @MainActor
    static func checkDiagnostics(storage: String) async throws {
        let service = ClipboardService.shared
        let board = service.pasteboard
        let folder = URL(filePath: storage, directoryHint: .isDirectory)
        let file = folder.appending(path: "archive.json")
        guard board.name != .general, MemOptIsolation.isolatedDefaults != nil,
              ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]?.isEmpty == false,
              let environment = DiagnosticsUploadService.environment else {
            throw BenchError("diagnostics requires isolated preferences, home and pasteboard")
        }
        defer { board.releaseGlobally() }
        let defaults = DeckUserDefaults.storage
        guard !DeckUserDefaults.diagnosticsUploadEnabled, DeckUserDefaults.diagnosticsClientId == nil,
              Diagnostics.begin(.capture) == nil else { throw BenchError("sharing started by default") }
        // Earlier releases saved the switch immediately and the identifier only at upload time.
        defaults.set(true, forKey: "diagnosticsUploadEnabled")
        guard DeckUserDefaults.diagnosticsUploadEnabled, let first = DeckUserDefaults.diagnosticsClientId,
              defaults.string(forKey: "diagnosticsClientId") == first.uuidString else {
            throw BenchError("lost sharing on upgrade before the first upload")
        }
        let id = UUID()
        defaults.set(id.uuidString, forKey: "diagnosticsClientId")
        defaults.set(false, forKey: "diagnosticsUploadEnabled")
        guard !DeckUserDefaults.diagnosticsUploadEnabled, DeckUserDefaults.diagnosticsClientId == nil else {
            throw BenchError("a saved identifier enabled sharing")
        }
        defaults.set(true, forKey: "diagnosticsUploadEnabled")
        guard DeckUserDefaults.diagnosticsUploadEnabled, DeckUserDefaults.diagnosticsClientId == id else {
            throw BenchError("lost sharing or the installation identifier on upgrade")
        }
        let recorder = Diagnostics(file: file, clientId: id, environment: environment)
        Diagnostics.current = recorder
        defer { if Diagnostics.current === recorder { DiagnosticsUploadService.shared.setEnabled(false) } }

        let secret = "private" + UUID().uuidString.filter(\.isLetter)
        DeckUserDefaults.soundEnabled = false
        DeckUserDefaults.isPaused = false
        service.changeCount = board.changeCount
        board.clearContents()
        guard board.setString(secret, forType: .string) else { throw BenchError("pasteboard write failed") }
        await service.checkForChanges()
        guard await wait(10, { UnfinishedWork.isEmpty }) else { throw BenchError("capture timed out") }
        let store = DeckDataStore.shared
        let (_, found) = try await runUISearch(store: store, keyword: secret, mode: .exact)
        guard found == 1, let item = store.items.first, service.paste(item),
              board.string(forType: .string) == secret else { throw BenchError("capture, search or paste failed") }
        let (_, empty) = try await runUISearch(store: store, keyword: secret + "absent", mode: .exact)
        guard empty == 0 else { throw BenchError("expected an empty result") }
        for _ in 0..<2 { await log.warn("private message \(secret)", code: -42) }
        recorder.observe()
        guard let preview = await recorder.preview(), !preview.contains(secret),
              let report = try JSONDecoder().decode([DiagnosticsReport].self, from: Data(preview.utf8)).first else {
            throw BenchError("missing report or leaked content")
        }
        for (operation, outcome) in [(DiagnosticsReport.Operation.capture, DiagnosticsReport.Outcome.success),
                                     (.historyWrite, .success), (.pasteboardWrite, .success),
                                     (.searchExact, .success), (.searchExact, .empty)] {
            let metric = report.metrics.first { $0.operation == operation && $0.outcome == outcome }
            guard metric?.bins.reduce(0, +) == 1 else { throw BenchError("wrong count for \(operation) \(outcome)") }
        }
        guard report.issues.contains(where: { $0.code == -42 && $0.count == 2 }) else { throw BenchError("warnings lost") }
        try JSONEncoder.pretty.encode(report).write(to: folder.appending(path: "report.json"))
        // A readable database file can outlive a failed schema setup.
        let manager = DeckSQLManager.shared
        manager.syncOnDBQueue { manager.table = nil }
        guard await manager.insert(item: item) == -1, manager.reinitialize(),
              let failed = await recorder.preview(),
              let record = try JSONDecoder().decode([DiagnosticsReport].self, from: Data(failed.utf8)).last,
              record.metrics.contains(where: { $0.operation == .historyWrite && $0.outcome == .databaseFailed }) else {
            throw BenchError("a missing table did not count as a failed write")
        }
        try await checkHistoryAccessReport(recorder, folder: folder)
        DiagnosticsUploadService.shared.setEnabled(false)
        guard Diagnostics.current == nil, !FileManager.default.fileExists(atPath: file.path),
              defaults.object(forKey: "diagnosticsUploadEnabled") as? Bool == false,
              DeckUserDefaults.diagnosticsClientId == nil, defaults.string(forKey: "diagnosticsClientId") == id.uuidString else {
            throw BenchError("consent withdrawal did not stop and discard collection")
        }
        DeckUserDefaults.diagnosticsUploadEnabled = true
        guard let renewed = DeckUserDefaults.diagnosticsClientId, renewed != id,
              DeckUserDefaults.diagnosticsClientId == renewed else { throw BenchError("incorrect identifier on re-enabling") }
        DeckUserDefaults.diagnosticsUploadEnabled = false
        print("MEMOPT_DIAGNOSTICS_OK")
    }

    private static func checkHistoryAccessReport(_ recorder: Diagnostics, folder: URL) async throws {
        let key = Data(UUID().uuidString.filter { $0 != "-" }.utf8)
        IsolatedKeychain["history"] = key
        MemOptIsolation.isProtected = true
        defer {
            MemOptIsolation.isProtected = false
            IsolatedKeychain.setPerson { true }
            IsolatedKeychain.setLocked(false)
        }
        recorder.observe(environment: DiagnosticsUploadService.environment)
        IsolatedKeychain.setLocked(true)
        guard await SecurityService.prepareKey() == nil else { throw BenchError("unexpected key while locked") }
        IsolatedKeychain.setLocked(false)
        IsolatedKeychain.setPerson { false }
        guard await SecurityService.prepareKey() == nil, await SecurityService.prepareKey() == nil,
              IsolatedKeychain.questions == 1 else { throw BenchError("refusal did not suppress the next question") }
        IsolatedKeychain.setPerson { true }
        guard await SecurityService.requestKey() != nil else { throw BenchError("could not grant access") }
        SecurityService.historyKey.forget()
        // The row predates the protection flag, as in an older database. Opening it twice repairs the mark only once.
        let manager = DeckSQLManager.shared
        guard await SecurityService.prepareKey() != nil, manager.reinitialize(), manager.reinitialize(),
              try await manager.fetchExportRowsBeforeCursor().rows.count == 1, IsolatedKeychain.questions == 2,
              let preview = await recorder.preview(), !preview.contains(String(decoding: key, as: UTF8.self)),
              !preview.contains(key.base64EncodedString()) else { throw BenchError("unexpected question or exposed key") }
        let reports = try JSONDecoder().decode([DiagnosticsReport].self, from: Data(preview.utf8))
        guard reports.map(\.environment.access.historyEncryption) == [false, true], let encrypted = reports.last else {
            throw BenchError("mixed encryption states")
        }
        for (operation, outcome) in [(DiagnosticsReport.Operation.historyKeyMetadata, DiagnosticsReport.Outcome.interactionNotAllowed),
                                     (.historyKeyOriginal, .cancelled), (.historyKeyAccess, .retrySuppressed),
                                     (.historyKeyOriginal, .success), (.historyKeySave, .success), (.historyKeyLocal, .success),
                                     (.historySchema, .marksUpdated), (.historySchema, .success), (.historyExportRead, .success)] {
            let metric = encrypted.metrics.first { $0.operation == operation && $0.outcome == outcome }
            guard metric?.bins.reduce(0, +) == 1 else { throw BenchError("wrong count for \(operation) \(outcome)") }
        }
        try JSONEncoder.pretty.encode(encrypted).write(to: folder.appending(path: "access-report.json"))
        print("MEMOPT_DIAGNOSTICS_ACCESS_OK")
    }
}
#endif
