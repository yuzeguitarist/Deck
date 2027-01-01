// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Memory benchmark for lossless optimization rounds.
// Debug only. Runs when this process sets DECK_MEMOPT_ACTIVE_FILE or
// DECK_MEMOPT_STORAGE. Never reads or writes the user's real Deck library.

import Foundation

enum MemOptBenchmark {
    struct StartupProbe {
        let callbackStarted: UInt64
        let setupStarted: UInt64
        let usage: SearchProcessUsage

        init(callbackStarted: UInt64) throws {
            self.callbackStarted = callbackStarted
            usage = try SearchProcessUsage.sample()
            setupStarted = DispatchTime.now().uptimeNanoseconds
        }
    }

    @MainActor
    static func run(startup: StartupProbe?, setupFinished: UInt64?) async throws {
        defer { MemOptIsolation.cleanupIsolatedDefaults() }
        guard let active = MemOptIsolation.active, let storage = MemOptIsolation.storageRoot else {
            throw BenchError("memopt active file missing")
        }
        let manager = DeckSQLManager.shared
        let dbDirectory = (manager.getStorageDirectory() as NSString).standardizingPath
        let expectedDirectory = (storage as NSString).appendingPathComponent("Deck")
        guard dbDirectory == expectedDirectory else {
            throw BenchError("database path escaped isolation")
        }
        let dbPath = (dbDirectory as NSString).appendingPathComponent("Deck.sqlite3")
        print("MEMOPT_DB \(dbPath)")

        switch active.scenario {
        case "build":
            try await buildFixture(manager: manager, dbPath: dbPath, active: active)
        case "suite":
            try await runSuite(manager: manager, dbPath: dbPath, active: active)
        case "interactive":
            try await runInteractive(manager: manager, dbPath: dbPath, active: active, storage: storage)
        case "submitted-search":
            try await runSubmittedSearch(manager: manager, dbPath: dbPath, active: active, storage: storage)
        case "cold-open-load":
            guard let startup, let setupFinished else { throw BenchError("isolated startup sample unavailable") }
            try await runColdOpenLoad(
                manager: manager, dbPath: dbPath, active: active, storage: storage,
                startup: startup, setupFinished: setupFinished
            )
        case "publication-race":
            try await runPublicationRace(manager: manager, dbPath: dbPath, active: active)
        case "search-quality":
            try await checkSearchQuality(manager: manager, dbPath: dbPath)
        case "search-relevance":
            try await measureSearchRelevance(manager: manager, dbPath: dbPath, fixture: active.fixture, storage: storage)
        case "hybrid-paging", "hybrid-fallback-paging":
            try await checkHybridPaging(manager: manager, dbPath: dbPath, active: active)
        case "paging":
            try await checkPaging(manager: manager, dbPath: dbPath)
        case "important-first":
            try await checkImportantFirst(manager: manager)
        case "history-mutations":
            try await checkHistoryMutations(manager: manager)
        case "diagnostics":
            try await checkDiagnostics(storage: storage)
        case "deferred-text":
            try await checkDeferredSearchText(manager: manager)
        case "semantic-backfill-check":
            try await checkSemanticBackfill(manager: manager, dbPath: dbPath)
        case "semantic-projection":
            try await checkSemanticProjection(manager: manager)
        case "semantic-lexical":
            try await checkSemanticLexicalRanking(manager: manager)
        case "encrypted-search-cache":
            try await checkEncryptedSearchCache()
        case "storage-upgrade":
            try await checkStorageUpgrade(manager: manager, storage: storage)
        case "app-intents":
            try await checkShortcutContent(manager: manager, storage: storage)
        case "history-transfer":
            try await checkHistoryTransfer(manager: manager, storage: storage)
        case "key-access":
            try await checkKeyAccess(manager: manager)
        case "old-histories":
            try await checkOldHistories(manager: manager)
        case "key-access-later":
            try await checkWorkBeforeAccess(manager: manager)
        case "filter-switch":
            await measureFilterSwitch(manager: manager)
        case "ai-chat":
            try await AIChatWindowCheck.run(output: active.output)
        case "remote-ai":
            try await RemoteAICheck.run()
        case "settings":
            try await SettingsWindowCheck.run(output: active.output)
        case "panel":
            try await PanelCheck.run(manager: manager, output: active.output)
        case "cloud-sync":
            try await CloudSyncCheck.run()
        case "paste-queue":
            try await PasteQueueCheck.run(output: active.output)
        case "input-lifecycle":
            try await checkInputLifecycle(manager: manager)
        case "paste-queue-motion":
            try await PasteQueueMotionCheck.run()
        case "pasteboard-fallback":
            try await checkPasteboardFallback(manager: manager)
        case "universal-clipboard":
            try await UniversalClipboardCheck.run(manager: manager)
        case "cursor-assistant":
            try await CursorAssistantCheck.run(manager: manager, output: active.output)
        case "welcome":
            try await WelcomeWindowCheck.run(output: active.output)
        case "deckclip":
            try await DeckClipHost.run(server: active.fixture)
        case "idle":
            try await IdleCheck.run()
        case "resident":
            try await ResidentCheck.run()
        case "renewal":
            try await RenewalCheck.run(manager: manager)
        case "panel-load":
            try await PanelLoadCheck.run(manager: manager)
        case "history-strip":
            try await HistoryStripCheck.run()
        case "panel-picture":
            guard #available(macOS 26.0, *) else { throw BenchError("panel-picture needs macOS 26 or later") }
            try await PanelPicture.run(manager: manager, scene: active.fixture, output: active.output)
        default:
            throw BenchError("unknown scenario \(active.scenario)")
        }
    }
}
#endif
