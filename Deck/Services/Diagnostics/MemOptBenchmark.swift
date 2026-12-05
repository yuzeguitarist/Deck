#if DEBUG
// Memory benchmark for lossless optimization rounds.
// Debug only. Runs when this process sets DECK_MEMOPT_ACTIVE_FILE or
// DECK_MEMOPT_STORAGE. Never reads or writes the user's real Deck library.

import CryptoKit
import Darwin
import Foundation
import NaturalLanguage
import Observation
@preconcurrency import SQLite
import SQLite3

enum MemOptBenchmark {
    struct StartupProbe {
        fileprivate let callbackStarted: UInt64
        fileprivate let setupStarted: UInt64
        fileprivate let usage: SearchProcessUsage

        init(callbackStarted: UInt64) throws {
            self.callbackStarted = callbackStarted
            usage = try SearchProcessUsage.sample()
            setupStarted = DispatchTime.now().uptimeNanoseconds
        }
    }

    @MainActor
    static func run(startup: StartupProbe?, setupFinished: UInt64?) async throws {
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
        case "filter-switch":
            await measureFilterSwitch(manager: manager)
        case "settings":
            try await SettingsWindowCheck.run(output: active.output)
        default:
            throw BenchError("unknown scenario \(active.scenario)")
        }
    }
}

// MARK: - Corpus

private struct LCG {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1
        return state
    }
    mutating func int(_ upper: Int) -> Int {
        Int(next() % UInt64(upper))
    }
}

private enum Corpus {
    static let version = 1
    static let count = 1_500
    static let baseTimestamp: Int64 = 1_700_000_000_000

    static func makeItems() -> [ClipboardItem] {
        var rng = LCG(state: 0xDEC0_0050)
        let words = [
            "clipboard", "history", "window", "swift", "memory", "search", "panel",
            "token", "buffer", "index", "query", "result", "cache", "row", "table"
        ]
        let apps = ["Safari", "Notes", "Xcode", "Terminal", "Finder"]
        var items: [ClipboardItem] = []
        items.reserveCapacity(count)
        for index in 0..<count {
            let planted = plant(index)
            let text: String
            let title: String?
            if let planted {
                text = planted.text
                title = planted.title
            } else if index % 37 == 0 {
                text = filler(&rng, words: words, length: 48 * 1024, salt: index)
                title = nil
            } else {
                text = filler(&rng, words: words, length: 700 + (index % 19) * 90, salt: index)
                title = nil
            }
            let data = Data(text.utf8)
            let app = apps[index % apps.count]
            items.append(ClipboardItem(
                pasteboardType: .string,
                data: data,
                previewData: nil,
                timestamp: baseTimestamp - Int64(index),
                appPath: "/Applications/\(app).app",
                appName: app,
                customTitle: title,
                searchText: text,
                contentLength: data.count,
                uniqueId: String(format: "memopt-%06d", index),
                itemType: .text
            ))
        }
        return items
    }

    private static func plant(_ index: Int) -> (text: String, title: String?)? {
        if index % 50 == 0 {
            let title = (index % 100 == 0) ? "Pinned alphaneedle" : nil
            return ("Project alphaneedle note \(index) kept for clipboard search", title)
        }
        if index % 53 == 0 {
            return ("A banana smoothie recipe with milk oats and honey \(index)", nil)
        }
        if index % 59 == 0 {
            return ("香蕉牛奶冰沙的做法和配料 \(index)", nil)
        }
        return nil
    }

    private static func filler(_ rng: inout LCG, words: [String], length: Int, salt: Int) -> String {
        var text = "item \(salt)"
        while text.utf8.count < length {
            text.append(" ")
            text.append(words[rng.int(words.count)])
        }
        if text.count > length {
            text = String(text.prefix(length))
        }
        return text
    }
}

// MARK: - Build / suite

private struct FixtureMarker: Codable {
    var version: Int
    var count: Int
    var persistence: String
}

@MainActor
private func buildFixture(manager: DeckSQLManager, dbPath: String, active: MemOptIsolation.Active) async throws {
    let counts = dbCounts(dbPath)
    guard counts.items == 0 else {
        throw BenchError("fixture build requires an empty database")
    }
    print("MEMOPT_PROGRESS insert \(Corpus.count)")
    let items = Corpus.makeItems()
    for (offset, item) in items.enumerated() {
        let id = await manager.insert(item: item, scheduleSemanticEmbedding: false)
        if id <= 0 {
            throw BenchError("insert failed at \(offset)")
        }
        if offset % 250 == 0 {
            print("MEMOPT_PROGRESS inserted \(offset)")
        }
    }
    print("MEMOPT_PROGRESS wait-embeddings")
    manager.reinitialize()
    let ready = await waitForEmbeddings(dbPath: dbPath, timeout: 900)
    if !ready {
        let left = dbCounts(dbPath)
        throw BenchError("embeddings did not finish items=\(left.items) embedded=\(left.embedded)")
    }
    print("MEMOPT_PROGRESS vacuum")
    let vacuumed = await manager.vacuumNow(reason: "memopt-fixture")
    if !vacuumed {
        throw BenchError("fixture vacuum failed")
    }
    let persistence = try persistenceDigest(dbPath: dbPath)
    let fixtureDir = URL(fileURLWithPath: active.fixture, isDirectory: true)
    try FileManager.default.createDirectory(at: fixtureDir, withIntermediateDirectories: true)
    let destination = fixtureDir.appendingPathComponent("Deck.sqlite3")
    for suffix in ["", "-wal", "-shm"] {
        let sourceURL = URL(fileURLWithPath: dbPath + suffix)
        let destinationURL = URL(fileURLWithPath: destination.path + suffix)
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        if FileManager.default.fileExists(atPath: sourceURL.path) {
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
        }
    }
    let integrity = try RawSQLite.integrityDescription(path: destination.path)
    if integrity != "ok" {
        throw BenchError("fixture integrity check returned \(integrity)")
    }
    let marker = FixtureMarker(version: Corpus.version, count: Corpus.count, persistence: persistence)
    let markerData = try JSONEncoder().encode(marker)
    try markerData.write(to: fixtureDir.appendingPathComponent("marker.json"))
    print("MEMOPT_FIXTURE \(destination.path) persistence=\(persistence)")
}

@MainActor
private func prepareFixture(
    manager: DeckSQLManager, dbPath: String, active: MemOptIsolation.Active
) async throws -> FixtureMarker {
    let markerURL = URL(fileURLWithPath: active.fixture, isDirectory: true).appendingPathComponent("marker.json")
    let marker = try JSONDecoder().decode(FixtureMarker.self, from: Data(contentsOf: markerURL))
    guard marker.version == Corpus.version, marker.count == Corpus.count else {
        throw BenchError("fixture marker mismatch")
    }
    manager.reinitialize()
    let counts = dbCounts(dbPath)
    guard counts.items == Corpus.count else {
        throw BenchError("fixture item count \(counts.items) != \(Corpus.count)")
    }
    let ready = await waitForEmbeddings(dbPath: dbPath, timeout: 60)
    if !ready {
        let left = dbCounts(dbPath)
        throw BenchError("embeddings did not finish items=\(left.items) embedded=\(left.embedded)")
    }
    try await Task.sleep(nanoseconds: 300_000_000)
    return marker
}

@MainActor
private func runSuite(manager: DeckSQLManager, dbPath: String, active: MemOptIsolation.Active) async throws {
    let marker = try await prepareFixture(manager: manager, dbPath: dbPath, active: active)
    let store = DeckDataStore.shared
    store.setPanelActive(true)
    var reports: [ScenarioReport] = []

    reports.append(try await measureLoad(store: store))
    let queries: [(String, SearchMode, String)] = [
        ("exact", .exact, "alphaneedle"),
        ("fuzzy", .fuzzy, "alphneedle"),
        ("mixed", .mixed, "alphaneedle"),
        ("mixed_fuzzy", .mixed, "alphneedle"),
        ("regex", .regex, "alpha[a-z]*needle"),
        ("semantic_en", .semantic, "banana smoothie"),
        ("semantic_zh", .semantic, "香蕉牛奶")
    ]
    var canonicalByName: [String: String] = [:]
    for query in queries {
        let report = try await measureSearch(store: store, name: query.0, mode: query.1, keyword: query.2)
        canonicalByName[query.0] = report.canonical_sha256
        reports.append(report)
        if query.0 != "semantic_en" && query.0 != "semantic_zh" && report.result_count == 0 {
            throw BenchError("\(query.0) returned no rows")
        }
    }

    reports.append(try await measureExtreme(store: store, expectedFuzzy: canonicalByName["mixed_fuzzy"] ?? ""))
    let maintained = try await measureMaintain(store: store, manager: manager, expectedExact: canonicalByName["exact"] ?? "")
    reports.append(maintained)

    let persistence = try persistenceDigest(dbPath: dbPath)
    if persistence != marker.persistence {
        throw BenchError("persistence bytes changed \(marker.persistence) -> \(persistence)")
    }

    let finalCounts = dbCounts(dbPath)
    let run = RunReport(
        run: active.run,
        db_path: dbPath,
        item_count: Int(finalCounts.items),
        embedding_count: Int(finalCounts.embedded),
        persistence_sha256: persistence,
        scenarios: reports
    )
    let outputDir = URL(fileURLWithPath: active.output, isDirectory: true)
    try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
    let data = try JSONEncoder.pretty.encode(run)
    let outputURL = outputDir.appendingPathComponent("run-\(active.run).json")
    try data.write(to: outputURL)
    print("MEMOPT_RUN \(outputURL.path)")
}

@MainActor
private func checkSemanticBackfill(manager: DeckSQLManager, dbPath: String) async throws {
    guard dbCounts(dbPath).items == 0 else { throw BenchError("semantic backfill check requires an empty database") }
    let item = ClipboardItem(
        pasteboardType: .string, data: Data(" ".utf8), previewData: nil, timestamp: 1,
        appPath: "", appName: "", searchText: " ", contentLength: 1,
        uniqueId: "semantic-backfill-check", itemType: .text
    )
    let id = await manager.insert(item: item, scheduleSemanticEmbedding: false)
    guard id > 0 else { throw BenchError("could not insert backfill fixture") }
    manager.storeSemanticEmbeddingSkipMarker(id: id, normalizedText: "", reason: "empty")

    func completedCheck() -> WeakWriterConnection? {
        manager.syncOnDBQueue {
            guard let db = manager.db, let check = manager.completedSemanticBackfillCheck?.connection,
                  check.value === db else { return nil }
            return check
        }
    }

    func resume(after previous: WeakWriterConnection) async throws -> WeakWriterConnection {
        manager.resumeDeferredSemanticEmbeddings()
        guard await wait(5, {
            completedCheck().map { $0 !== previous } == true &&
                manager.semanticEmbeddingBackfillStateQueue.sync { !manager.semanticEmbeddingBackfillInProgress }
        }),
              let current = completedCheck() else { throw BenchError("semantic backfill did not renew the check") }
        let counts = dbCounts(dbPath)
        guard counts.items == 1, counts.embedded == 1 else { throw BenchError("semantic backfill did not restore the embedding") }
        return current
    }

    let initial = try manager.syncOnDBQueue {
        manager.scheduleSemanticEmbeddingBackfillIfNeeded()
        guard let check = manager.completedSemanticBackfillCheck?.connection else { throw BenchError("no completed semantic backfill check") }
        manager.scheduleSemanticEmbeddingBackfillIfNeeded()
        guard manager.completedSemanticBackfillCheck?.connection === check else {
            throw BenchError("unchanged database repeated the semantic backfill scan")
        }
        return check
    }
    let delete = "DELETE FROM ClipboardHistory_embedding WHERE id = ?"
    try manager.syncOnDBQueue { _ = try manager.db?.run(delete, id) }
    let afterLocal = try await resume(after: initial)
    do {
        let external = try Connection(dbPath)
        external.busyTimeout = 1
        try external.run(delete, id)
    }
    let afterExternal = try await resume(after: afterLocal)
    manager.reinitialize()
    _ = try await resume(after: afterExternal)
    print("MEMOPT_SEMANTIC_BACKFILL_OK")
}

@MainActor
private func checkSemanticProjection(manager: DeckSQLManager) async throws {
    let key = SymmetricKey(size: .bits256)
    func seal(_ bytes: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(bytes, using: key).combined else {
            throw BenchError("missing semantic fixture ciphertext")
        }
        return combined
    }

    let scope = manager.encryptedSearchCache.scope
    let isCurrent: @Sendable () -> Bool = { manager.encryptedSearchCache.scope == scope }
    let loadKey: @Sendable () async -> SymmetricKey? = { pthread_main_np() == 0 ? key : nil }
    let vector: [Float] = [1, 0, 0]
    let encryptedVector = try seal(vector.withUnsafeBufferPointer { Data(buffer: $0) })
    let count = Const.pageSize * 2 + 3
    let expectedText: [Int64: String] = try manager.syncOnDBQueue {
        guard let db = manager.db else { throw BenchError("missing semantic fixture database") }
        let history = Table("ClipboardHistory")
        let embeddings = Table("ClipboardHistory_embedding")
        var expected: [Int64: String] = [:]
        // Publish each candidate and its fixture embedding in the same commit.
        try db.transaction {
            for index in 0..<count {
                let text = index == 0
                    ? String(repeating: " ", count: ClipboardItem.deferredSearchTextThreshold + 1) + "long semantic text"
                    : "Semantic text \(index)"
                let bytes = Data(text.utf8)
                let ciphertext = try seal(bytes).base64EncodedString()
                let id = try db.run(history.insert(
                    Col.uniqueId <- "semantic-projection-\(index)", Col.type <- PasteboardType.string.rawValue,
                    Col.itemType <- ClipItemType.text.rawValue, Col.data <- Data(), Col.ts <- 1,
                    Col.appPath <- "", Col.appName <- "", Col.searchText <- ciphertext, Col.length <- bytes.count,
                    Col.isEncrypted <- true
                ))
                let normalized = SemanticSearchService.normalizedSemanticText(text)
                expected[id] = normalized
                let hash = SemanticSearchService.semanticTextHash(normalizedText: normalized)
                try db.run(embeddings.insert(
                    EmbeddingCol.id <- id, EmbeddingCol.textHash <- hash, EmbeddingCol.embedding <- encryptedVector
                ))
            }
        }
        return expected
    }

    let rows = await manager.fetchListPage(limit: count)
    let candidates = await manager.prepareSemanticCandidates(
        in: rows, securityMode: true, isCurrent: isCurrent, loadKey: loadKey
    )
    let expectedOrder = expectedText.keys.sorted(by: >)
    guard candidates.map(\.id) == expectedOrder,
          candidates.allSatisfy({ $0.normalizedText == expectedText[$0.id] }) else {
        throw BenchError("semantic projection changed the normalized text or candidate order")
    }
    let hashes = expectedText.mapValues { SemanticSearchService.semanticTextHash(normalizedText: $0) }
    var staleHashes = hashes
    staleHashes[expectedOrder[0]] = "stale"
    let cached = await manager.fetchSemanticEmbeddings(
        expectedHashes: staleHashes, securityMode: true, isCurrent: isCurrent, loadKey: loadKey
    )
    guard cached.keys.sorted(by: >) == Array(expectedOrder.dropFirst()),
          cached.values.allSatisfy({ $0 == vector }) else {
        throw BenchError("semantic embedding loader accepted stale data or failed to decrypt a match")
    }

    let ranked = await SemanticSearchService.shared.rank(
        normalizedQuery: "semantic query", queryVector: vector, candidates: candidates, limit: count,
        loadEmbeddings: { requested in
            await manager.fetchSemanticEmbeddings(
                expectedHashes: requested, securityMode: true, isCurrent: isCurrent, loadKey: loadKey
            )
        },
        isCurrent: isCurrent,
        storeEmbedding: { _, _, _ in }
    )
    guard ranked == expectedOrder else { throw BenchError("semantic ranking changed tie order") }
    let revoked = await SemanticSearchService.shared.rank(
        normalizedQuery: "semantic query", queryVector: vector, candidates: candidates, limit: count,
        loadEmbeddings: { _ in
            manager.encryptedSearchCache.invalidate(revokingScope: true)
            return cached
        },
        isCurrent: isCurrent,
        storeEmbedding: { _, _, _ in }
    )
    guard revoked.isEmpty else { throw BenchError("revoked semantic search returned matches") }
    print("MEMOPT_SEMANTIC_PROJECTION_OK")
}

@MainActor
private func checkSemanticLexicalRanking(manager: DeckSQLManager) async throws {
    enum Storage { case plain, sealed, corrupt }
    let db = try Connection(.inMemory)
    let key = SymmetricKey(size: .bits256)
    let longText = String(repeating: "x", count: ClipboardItem.deferredSearchTextThreshold + 1) + " Café Needle"
    let corruptBox = String(repeating: "AQID", count: 16)
    let fixtures: [(id: Int64, text: String, app: String, title: String?, storage: Storage)] = [
        (99, "Corrupt envelope: café needle", "", nil, .corrupt),
        (65, " \tCAFE NEEDLE ", "", nil, .plain),
        (90, corruptBox, "", nil, .corrupt),
        (10, "unrelated", "Café Needle Search", nil, .sealed),
        (4, "prefix café needle suffix", "", nil, .sealed),
        (7, "unrelated", "", "Bóost outside cap", .plain),
        (20, "unrelated", "", "  CAFÉ\r\nNEEDLE  ", .sealed),
        (70, longText, "", nil, .sealed),
        (50, "unrelated", "", "Boost Édition Café Needle", .plain)
    ]

    func readRows(_ table: Table) throws -> [Row] {
        try fixtures.map { record in
            guard let row = try db.pluck(table.filter(Col.id == record.id)) else {
                throw BenchError("missing lexical fixture row \(record.id)")
            }
            return row
        }
    }

    func fixtureRows(_ table: Table, encrypted: Bool) throws -> [Row] {
        try db.run(table.create { columns in
            columns.column(Col.id, primaryKey: true)
            columns.column(Col.uniqueId)
            columns.column(Col.type)
            columns.column(Col.itemType)
            columns.column(Col.data)
            columns.column(Col.previewData)
            columns.column(Col.ts)
            columns.column(Col.appPath)
            columns.column(Col.appName)
            columns.column(Col.customTitle)
            columns.column(Col.searchText)
            columns.column(Col.length)
            columns.column(Col.tagId)
            columns.column(Col.blobPath)
            columns.column(Col.isEncrypted)
        })
        for record in fixtures {
            func encode(_ text: String) throws -> String {
                guard encrypted, record.storage == .sealed else { return text }
                guard let combined = try AES.GCM.seal(Data(text.utf8), using: key).combined else {
                    throw BenchError("missing lexical fixture ciphertext")
                }
                return combined.base64EncodedString()
            }
            try db.run(table.insert(
                Col.id <- record.id, Col.uniqueId <- "lexical-\(record.id)", Col.type <- PasteboardType.string.rawValue,
                Col.itemType <- ClipItemType.text.rawValue, Col.data <- Data(), Col.ts <- 1,
                Col.appPath <- "", Col.appName <- encode(record.app), Col.customTitle <- record.title.map(encode),
                Col.searchText <- encode(record.text), Col.length <- record.text.utf8.count, Col.tagId <- -1,
                Col.isEncrypted <- (encrypted && record.storage != .plain)
            ))
        }
        return try readRows(table)
    }

    let fixture = Table("fixture")
    let originalRows = try fixtureRows(fixture, encrypted: true)
    let originalByID = Dictionary(uniqueKeysWithValues: zip(fixtures.map(\.id), originalRows))
    guard let malformed = try db.pluck(fixture.select(Col.id, Col.ts, Col.searchText).filter(Col.id == 99)) else {
        throw BenchError("could not project malformed lexical row")
    }
    let rows = [malformed] + originalRows
    let plaintext = try fixtureRows(Table("plaintext"), encrypted: false)
    let semanticCandidates = await manager.prepareSemanticCandidates(
        in: [malformed] + plaintext, securityMode: false, isCurrent: { true }, loadKey: { nil }
    )
    guard semanticCandidates.map(\.id) == fixtures.map(\.id) else {
        throw BenchError("a malformed row entered the semantic candidate window")
    }
    let items = await manager.mapRowsToClipboardItems(plaintext, loadFullData: true)
    let query = "caFe neEdLe"
    let expected: [Int64] = [65, 20, 50, 99, 4, 70, 10, 90, 7]
    let semantic = SemanticSearchService.shared
    guard items.map(\.id) == fixtures.map({ Optional($0.id) }),
          items.map(\.searchText) == fixtures.map(\.text),
          items.first(where: { $0.id == 20 })?.displayTitle == "CAFÉ NEEDLE",
          items.map({ semantic.lexicalMatchStrength(query: query, text: $0.searchText, title: $0.displayTitle,
                                                     appName: $0.appName) }) == [2, 4, 0, 1, 2, 0, 4, 2, 3],
          semantic.rerankByLexicalMatch(items, keyword: query, fields: { ($0.searchText, $0.displayTitle, $0.appName) })
              .compactMap(\.id) == expected else {
        throw BenchError("plaintext lexical oracle did not match the fixture scores")
    }

    func rawTextFields(_ row: Row) throws -> [Data?] {
        let fields: [String?] = [try row.get(Col.searchText), try row.get(Col.appName), try row.get(Col.customTitle)]
        return fields.map { $0.map { Data($0.utf8) } }
    }

    func check(_ ranked: [(id: Int64, row: Row)]?, expected: [Int64]) throws {
        guard let ranked, ranked.map(\.id) == expected else {
            throw BenchError("semantic lexical order was \(ranked?.map(\.id) ?? []), expected \(expected)")
        }
        for (id, row) in ranked {
            guard let original = originalByID[id], try row.get(Col.id) == id,
                  try rawTextFields(row) == rawTextFields(original),
                  try row.get(Col.isEncrypted) == original.get(Col.isEncrypted) else {
                throw BenchError("semantic lexical ranking changed the returned row \(id)")
            }
        }
    }

    let cache = EncryptedSearchCache()
    let scope = cache.scope
    let isCurrent: @Sendable () -> Bool = { cache.scope == scope }
    let loadKey: @Sendable () async -> SymmetricKey? = { pthread_main_np() == 0 ? key : nil }
    try await check(DeckDataStore.rankHybridRows(
        rows, keyword: query, titleKeyword: nil, limit: expected.count + 1,
        securityMode: true, isCurrent: isCurrent, loadKey: loadKey
    ), expected: expected)
    // The title below the cutoff cannot displace a row inside the cutoff.
    try await check(DeckDataStore.rankHybridRows(
        rows, keyword: query, titleKeyword: "boost", limit: 3,
        securityMode: false, isCurrent: isCurrent, loadKey: loadKey
    ), expected: [50, 65, 20])
    try await check(DeckDataStore.rankHybridRows(
        rows, keyword: query, titleKeyword: query, limit: 3,
        securityMode: true, isCurrent: isCurrent, loadKey: loadKey
    ), expected: [20, 50, 65])
    try await check(DeckDataStore.rankHybridRows(
        rows, keyword: corruptBox, titleKeyword: nil, limit: 1,
        securityMode: true, isCurrent: isCurrent, loadKey: loadKey
    ), expected: [90])

    let updatedText = String(repeating: "x", count: longText.utf8.count)
    guard let updatedCiphertext = try AES.GCM.seal(Data(updatedText.utf8), using: key).combined else {
        throw BenchError("missing updated lexical fixture ciphertext")
    }
    try db.run(fixture.filter(Col.id == 70).update(Col.searchText <- updatedCiphertext.base64EncodedString()))
    try await check(DeckDataStore.rankHybridRows(
        rows, keyword: query, titleKeyword: nil, limit: expected.count + 1,
        securityMode: true, isCurrent: isCurrent, loadKey: loadKey
    ), expected: expected)
    let refreshed = await DeckDataStore.rankHybridRows(
        try readRows(fixture), keyword: query, titleKeyword: nil, limit: expected.count,
        securityMode: true, isCurrent: isCurrent, loadKey: loadKey
    )
    guard refreshed?.map(\.id) == [65, 20, 50, 99, 4, 10, 90, 7, 70] else {
        throw BenchError("semantic lexical ranking did not distinguish old and fresh reads")
    }

    let unavailable = await DeckDataStore.rankHybridRows(
        rows, keyword: query, titleKeyword: nil, limit: 3, securityMode: true, isCurrent: isCurrent, loadKey: { nil }
    )
    let revoked = await DeckDataStore.rankHybridRows(
        rows, keyword: query, titleKeyword: nil, limit: 3, securityMode: true, isCurrent: isCurrent
    ) {
        cache.invalidate(revokingScope: true)
        return key
    }
    guard unavailable == nil, revoked == nil, !isCurrent() else {
        throw BenchError("semantic lexical ranking survived unavailable or revoked key access")
    }
    print("MEMOPT_SEMANTIC_LEXICAL_OK")
}

@MainActor
private func checkPaging(manager: DeckSQLManager, dbPath: String) async throws {
    guard dbCounts(dbPath).items == 0 else { throw BenchError("paging requires an empty database") }
    let count = Const.pageSize * 3 + 8
    let rowsPerTimestamp = 8
    // Insert increasing IDs within each timestamp. Descending history reverses each group.
    let displayOrder = stride(from: 0, to: count, by: rowsPerTimestamp).flatMap { start in
        (start..<min(start + rowsPerTimestamp, count)).reversed()
    }
    let itemIDs = displayOrder.map { "paging-\($0)" }
    let safariIDs = displayOrder.filter { $0.isMultiple(of: 2) }.map { "paging-\($0)" }
    let withoutNotesIDs = displayOrder.filter { $0 % rowsPerTimestamp != 3 }.map { "paging-\($0)" }
    let tagId = 12
    let taggedIDs = displayOrder.filter { $0.isMultiple(of: 3) }.map { "paging-\($0)" }
    for index in 0..<count {
        let text = "deckpaging result \(index)"
        let uniqueId = "paging-\(index)"
        let isSafari = index.isMultiple(of: 2)
        let isNotes = index % rowsPerTimestamp == 3
        let appName = isSafari ? "Safari" : (isNotes ? "Notes" : "TextEdit")
        let itemType: ClipItemType = isSafari ? .text : (isNotes ? .richText : .code)
        let item = ClipboardItem(
            pasteboardType: .string, data: Data(text.utf8), previewData: nil,
            timestamp: 1_700_000_000_000 - Int64(index / rowsPerTimestamp), appPath: "", appName: appName,
            searchText: text, contentLength: text.utf8.count,
            tagId: index.isMultiple(of: 3) ? tagId : -1, uniqueId: uniqueId,
            itemType: itemType
        )
        guard await manager.insert(item: item, scheduleSemanticEmbedding: false) > 0 else {
            throw BenchError("could not insert paging row \(index)")
        }
    }

    let composed = "caf\u{E9}"
    let bytes = Data(composed.utf8)
    let item = ClipboardItem(
        pasteboardType: .string, data: bytes, previewData: nil, timestamp: 0, appPath: "", appName: "",
        searchText: composed, contentLength: bytes.count, itemType: .text
    )
    item.searchText = "cafe\u{301}"
    guard item.data == bytes, item.loadFullData() == bytes else {
        throw BenchError("canonically equivalent search text changed clipboard bytes")
    }

    let store = DeckDataStore.shared
    store.setPanelActive(true)
    await store.loadInitialData()
    while store.hasMoreData {
        let generation = store.historyLoadGeneration
        store.loadNextPage()
        guard await wait(5, { store.historyLoadGeneration != generation }) else {
            throw BenchError("history paging did not complete")
        }
    }
    guard store.items.map(\.uniqueId) == itemIDs, await store.jumpToTrueListTail() else {
        throw BenchError("history forward pages or jump to oldest changed order")
    }
    while store.hasNewerDataBeforeCurrentWindow {
        guard await store.loadNewerPageBeforeCurrentWindow() else {
            throw BenchError("history backward page did not load")
        }
    }
    guard store.items.map(\.uniqueId) == itemIDs else {
        throw BenchError("history backward pages changed order")
    }

    let filters: [(types: [String]?, tagId: Int, expectedIDs: [String])] = [
        (["text"], -1, safariIDs),
        (["code", "text", "text"], -1, withoutNotesIDs),
        (nil, tagId, taggedIDs),
    ]
    let firstPageSize = DeckUserDefaults.contextAwareEnabled ? Const.pageSize : store.initialPresentationPageSize
    for (types, tagId, expectedIDs) in filters {
        store.search(keyword: "", typeFilter: types, tagId: tagId, ruleFilters: .init(), searchMode: .semantic)
        guard await wait(10, { store.appliedSearchSerial == store.searchSerial }),
              store.items.map(\.uniqueId) == Array(expectedIDs.prefix(firstPageSize)),
              store.hasMoreData else {
            throw BenchError("type or tag filter did not return the initial presentation page")
        }
        guard store.searchMemoryTrimTask == nil else {
            throw BenchError("type or tag filter scheduled search memory maintenance")
        }
        if tagId != -1 {
            let incomingTag = DeckTag(id: tagId + 1, name: "Paging Fixture Group", colorIndex: 0, isSystem: false)
            let defaults = UserDefaults.standard
            let originalArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            var arguments = originalArguments
            arguments[PrefKey.userTags.rawValue] = try JSONEncoder().encode([incomingTag])
            defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            defer {
                defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
                defaults.setVolatileDomain(originalArguments, forName: UserDefaults.argumentDomain)
            }
            guard DeckUserDefaults.userTags == [incomingTag] else {
                throw BenchError("could not isolate paging fixture tag preferences")
            }
            let text = "shared group item"
            let incoming = ClipboardItem(
                pasteboardType: .string, data: Data(text.utf8), previewData: nil,
                timestamp: 1_700_000_000_001, appPath: "", appName: "MemOpt",
                searchText: text, contentLength: text.utf8.count
            )
            await store.receiveGroup(name: incomingTag.name, colorHex: incomingTag.colorHex, items: [incoming])
            guard let incomingID = incoming.id, incomingID > 0,
                  store.hasMoreData, store.items.map(\.uniqueId) == Array(expectedIDs.prefix(firstPageSize)),
                  await manager.delete(id: incomingID) != nil else {
                throw BenchError("receiving a separate group broke filtered paging")
            }
        }
        while store.hasMoreData && store.items.count < expectedIDs.count {
            let generation = store.historyLoadGeneration
            let previousCount = store.items.count
            store.loadNextPage()
            guard await wait(5, { store.historyLoadGeneration != generation }), store.items.count > previousCount else {
                throw BenchError("type or tag filter paging did not complete")
            }
        }
        guard store.items.map(\.uniqueId) == expectedIDs, !store.hasMoreData else {
            throw BenchError("type or tag filter paging lost, duplicated or reordered rows")
        }
    }

    var excludeNotes = SearchRuleFilters()
    excludeNotes.appNamesExclude = ["Notes"]
    store.search(keyword: "", typeFilter: nil, tagId: -1, ruleFilters: excludeNotes, searchMode: .exact)
    guard await wait(10, { store.appliedSearchSerial == store.searchSerial }),
          store.items.map(\.uniqueId) == Array(withoutNotesIDs.prefix(Const.pageSize)) else {
        throw BenchError("non-keyword rule did not return the newest matching rows")
    }
    guard await store.jumpToTrueListTail(),
          store.items.map(\.uniqueId) == Array(withoutNotesIDs.suffix(Const.pageSize)),
          !store.hasMoreData, store.hasNewerDataBeforeCurrentWindow else {
        throw BenchError("non-keyword rule jump did not preserve the oldest matching page and continuation")
    }
    for visibleCount in stride(from: Const.pageSize * 2, to: withoutNotesIDs.count + Const.pageSize, by: Const.pageSize) {
        guard store.hasNewerDataBeforeCurrentWindow, await store.loadNewerPageBeforeCurrentWindow(),
              store.items.map(\.uniqueId) == Array(withoutNotesIDs.suffix(visibleCount)) else {
            throw BenchError("non-keyword rule newer pages lost, duplicated or reordered rows")
        }
    }
    guard !store.hasNewerDataBeforeCurrentWindow else {
        throw BenchError("non-keyword rule still advertised newer rows after reaching the newest match")
    }

    var rules = SearchRuleFilters()
    rules.appNames = ["Safari"]
    store.search(keyword: "deckpaging", typeFilter: nil, tagId: -1, ruleFilters: rules, searchMode: .mixed)
    guard await wait(10, { store.appliedSearchSerial == store.searchSerial }), store.hasMoreData else {
        throw BenchError("filtered keyword search did not expose a second page")
    }
    let firstPage = store.items.map(\.uniqueId)
    store.loadNextPage()
    guard await wait(5, { !store.isLoading }), store.items.map(\.uniqueId) == safariIDs,
          firstPage == Array(safariIDs.prefix(Const.pageSize)) else {
        throw BenchError("filtered keyword pages lost, duplicated or reordered rows")
    }
    guard await store.jumpToTrueListTail(), await store.loadNewerPageBeforeCurrentWindow(),
          store.items.map(\.uniqueId) == safariIDs else {
        throw BenchError("filtered keyword backward pages changed order")
    }

    guard await store.jumpToTrueListHead(), store.hasMoreData else {
        throw BenchError("filtered keyword jump to newest did not restore the first page")
    }
    store.loadNextPage()
    store.search(keyword: "no-such-paging-result", typeFilter: nil, tagId: -1, ruleFilters: .init(), searchMode: .exact)
    guard await wait(10, { store.appliedSearchSerial == store.searchSerial }),
          store.items.isEmpty, !store.isLoading else {
        throw BenchError("an old page replaced the new search")
    }

    let taggedIDSet = Set(taggedIDs)
    let taggedSafariIDs = safariIDs.filter(taggedIDSet.contains)
    let quotedRegex = await manager.searchWithRegex(pattern: "[']?deckpaging", typeFilter: ["text"], tagId: tagId, limit: count)
    let nulRegex = await manager.searchWithRegex(pattern: "deckpaging\u{0} result", typeFilter: ["text"], tagId: tagId, limit: count)
    guard quotedRegex.compactMap({ try? $0.get(Col.uniqueId) }) == taggedSafariIDs, nulRegex.isEmpty else {
        throw BenchError("quoted or NUL-containing regex changed the type-and-tag result")
    }
    try await checkTagSwitching(store: store, tagId: tagId, allIDs: safariIDs, taggedIDs: taggedSafariIDs)
    store.setPanelActive(false)
    guard let trim = store.searchMemoryTrimTask else {
        throw BenchError("closing the panel did not schedule SQLite memory maintenance")
    }
    for _ in 0..<7 {
        store.notePanelWillPresent()
        store.setPanelActive(true)
        store.setPanelActive(false)
    }
    store.notePanelWillPresent()
    let deadline = store.searchMemoryTrimDeadline
    guard await wait(4, { store.searchMemoryTrimDeadline > deadline && store.searchMemoryTrimTask != nil }) else {
        throw BenchError("SQLite memory maintenance was not deferred while presenting")
    }
    store.setPanelActive(true)
    await trim.value
    guard store.searchMemoryTrimTask == nil else {
        throw BenchError("the panel close burst replaced the scheduled maintenance task")
    }
    print("MEMOPT_PANEL_TRIM_OK closes=8")

    guard await manager.vacuumNow(reason: "memopt-paging"),
          try RawSQLite.integrityDescription(path: dbPath) == "ok", dbCounts(dbPath).items == count else {
        throw BenchError("vacuum changed paging fixture rows")
    }
    print("MEMOPT_PAGING_OK history=\(count) filtered=\(safariIDs.count) ruleOnly=\(withoutNotesIDs.count)")
}

@MainActor
private func checkTagSwitching(store: DeckDataStore, tagId: Int, allIDs: [String], taggedIDs: [String]) async throws {
    let viewModel = DeckViewModel.shared
    let originalTags = viewModel.tags
    guard let all = originalTags.first(where: { $0.id == 1 }) else { throw BenchError("missing All tag") }
    let custom = DeckTag(id: tagId, name: "Paging Fixture Tag", colorIndex: 0, isSystem: false)
    let appRule = "\(SearchRuleToken.marker)app:Safari"
    let query = "/deckpaging/ \(appRule)"
    var parked: CheckedContinuation<Void, Never>?
    var parkedSerial: UInt64?
    var oldSearchFinished = false
    var publications: [UInt64] = []
    var started: UInt64?
    store.benchmarkSearchEvent = { event, serial in
        switch event {
        case .started: started = DispatchTime.now().uptimeNanoseconds
        case .published: publications.append(serial)
        case .finished: if serial == parkedSerial { oldSearchFinished = true }
        }
    }
    defer {
        parked?.resume()
        store.benchmarkBeforeSearchPublication = nil
        store.benchmarkSearchEvent = nil
        viewModel.resetSearchState()
        viewModel.tags = originalTags
    }
    viewModel.resetSearchState()
    viewModel.tags.append(custom)
    viewModel.query = query
    viewModel.onSearchChanged()
    viewModel.flushPendingSearch()
    guard await wait(10, { !viewModel.hasPendingSearch }) else { throw BenchError("initial tag query did not finish") }

    let switches = [(custom, taggedIDs, false), (all, allIDs, true), (custom, taggedIDs, true), (all, allIDs, false)]
    var explicitSamples: [Double] = []
    var debouncedSamples: [Double] = []
    for _ in 0..<4 {
        for (tag, expected, explicit) in switches {
            started = nil
            publications.removeAll(keepingCapacity: true)
            let input = DispatchTime.now().uptimeNanoseconds
            if explicit {
                viewModel.selectTag(tag)
            } else {
                viewModel.selectedTagId = tag.id
                viewModel.onSearchChanged()
            }
            guard await wait(10, { !viewModel.hasPendingSearch }), let started,
                  publications == [store.searchSerial], viewModel.query == query, viewModel.selectedTagId == tag.id,
                  store.lastSearchContext?.ruleFilters.appNames == ["Safari"],
                  store.items.map(\.uniqueId) == Array(expected.prefix(Const.pageSize)) else {
                throw BenchError("tag \(tag.id) selected \(store.items.count) rows and published \(publications.count) times")
            }
            let elapsed = Double(started - input) / 1_000_000
            if explicit { explicitSamples.append(elapsed) } else { debouncedSamples.append(elapsed) }
        }
    }

    publications.removeAll(keepingCapacity: true)
    store.benchmarkBeforeSearchPublication = { serial in
        guard parkedSerial == nil else { return }
        parkedSerial = serial
        await withCheckedContinuation { parked = $0 }
    }
    viewModel.selectTag(custom)
    guard await wait(10, { parked != nil }) else { throw BenchError("old tag search did not reach publication") }
    viewModel.query = "/deckpaging result/ \(appRule)"
    viewModel.onSearchChanged()
    viewModel.selectTag(all)
    guard await wait(10, { !viewModel.hasPendingSearch }), store.lastSearchContext?.keyword == "/deckpaging result/",
          store.items.map(\.uniqueId) == Array(allIDs.prefix(Const.pageSize)) else {
        throw BenchError("latest tag switch did not use the edited query")
    }
    parked?.resume()
    parked = nil
    guard await wait(10, { oldSearchFinished }), publications == [store.searchSerial] else {
        throw BenchError("a superseded tag search published after the latest selection")
    }
    let explicit = explicitSamples.sorted()[4]
    let debounced = debouncedSamples.sorted()[4]
    print("MEMOPT_TAG_SWITCH explicit_start_p50_ms=\(explicit) debounced_start_p50_ms=\(debounced)")
}

@MainActor
private func checkHybridPaging(
    manager: DeckSQLManager, dbPath: String, active: MemOptIsolation.Active
) async throws {
    _ = try await prepareFixture(manager: manager, dbPath: dbPath, active: active)
    let keyword = "banana smoothie"
    let firstPageCount = Const.pageSize
    let pageCount = firstPageCount * 2
    let textType = [ClipItemType.text.rawValue]
    let semantic = SemanticSearchService.shared
    guard let vector = await semantic.queryVector(for: keyword) else {
        throw BenchError("hybrid paging requires a query embedding")
    }
    let usesIndex = active.scenario == "hybrid-paging"
    if !usesIndex { manager.dbPathLock.withLock { manager.vecReadsSuspendedForEncryption = true } }
    defer {
        if !usesIndex { manager.dbPathLock.withLock { manager.vecReadsSuspendedForEncryption = false } }
    }
    let candidates = await manager.searchVecCandidates(queryVector: vector, limit: pageCount)
    let distanceLimit = semantic.maxDistance(for: keyword)
    let indexedCount = candidates.filter { $0.distance <= distanceLimit }.count
    guard indexedCount == (usesIndex ? pageCount : 0) else {
        throw BenchError("hybrid paging did not enter the requested vector path")
    }

    let store = DeckDataStore.shared
    store.setPanelActive(true)
    guard let reference = await store.searchItemsForAI(
        keyword: keyword, typeFilter: textType, tagId: -1, ruleFilters: .init(),
        preferredMode: .semantic, useAutoMode: false, limit: firstPageCount
    ), reference.usedMode == .semantic, reference.items.count == firstPageCount else {
        throw BenchError("hybrid paging requires a full reference page")
    }
    let referencePage = canonicalText(reference.items)

    func firstTwoPages(_ rules: SearchRuleFilters) async throws -> (rows: String, total: Int) {
        let previousSearch = store.searchSerial
        store.search(keyword: keyword, typeFilter: textType, tagId: -1, ruleFilters: rules, searchMode: .semantic)
        guard store.searchSerial != previousSearch, await wait(10, { store.appliedSearchSerial == store.searchSerial }),
              store.items.count == firstPageCount, store.hasMoreData, canonicalText(store.items) == referencePage else {
            throw BenchError("hybrid first page differed from the eager search")
        }
        let total = store.benchmarkLogicalCount()
        let projected = store.benchmarkHybridProjectionCount
        guard projected == (rules.isEmpty ? total : 0) else {
            throw BenchError("hybrid projected \(projected) of \(total) hits with rules=\(!rules.isEmpty)")
        }
        store.loadNextPage()
        guard total >= pageCount, await wait(5, { !store.isLoading }), store.items.count == pageCount,
              Set(store.items.compactMap(\.id)).count == pageCount,
              store.hasMoreData == (total > pageCount) else {
            throw BenchError("hybrid pagination lost, duplicated or prematurely exhausted rows")
        }
        return (canonicalText(store.items), total)
    }

    // The image exclusion keeps the eager rule-filter path on this all-text fixture.
    var sameTextOnlyRules = SearchRuleFilters()
    sameTextOnlyRules.excludeTypes = [.image]
    let eager = try await firstTwoPages(sameTextOnlyRules)
    let normal = try await firstTwoPages(.init())
    guard normal.total == eager.total, normal.rows == eager.rows else {
        throw BenchError("hybrid search changed the eager ordering or metadata across pages")
    }
    print("MEMOPT_HYBRID_PAGING_OK indexed=\(usesIndex) displayed=\(pageCount) hits=\(normal.total) sha256=\(SHA256Hex(normal.rows))")
}

@MainActor
private func checkSearchQuality(manager: DeckSQLManager, dbPath: String) async throws {
    guard dbCounts(dbPath).items == 0 else { throw BenchError("search quality requires an empty database") }
    let titleOnlyTag = 182
    let titleQuery = "title only recovery"
    let englishQuery = "recover missing pictures"
    let chineseQuery = "面试准备"
    let fixtures: [(id: String, text: String, title: String?, tagId: Int)] = [
        ("regex-match", "alphaexampleneedle", nil, -1),
        ("regex-decoy", "alpha0needle", nil, -1),
        ("en-literal", englishQuery, nil, -1),
        ("en-paraphrase", "Restore lost photos from a backup archive", nil, -1),
        ("en-decoy", "Recover missing music by downloading an album again", nil, -1),
        ("zh-literal", chineseQuery, nil, -1),
        ("zh-paraphrase", "应聘前练习回答招聘常见问题", nil, -1),
        ("zh-decoy", "整理办公室的打印机和桌椅", nil, -1),
        ("title-only", "", titleQuery, titleOnlyTag)
    ]
    for (offset, example) in fixtures.enumerated() {
        let payload = Data((example.text.isEmpty ? "payload without searchable text" : example.text).utf8)
        let item = ClipboardItem(
            pasteboardType: .string, data: payload, previewData: nil,
            timestamp: Corpus.baseTimestamp - Int64(offset), appPath: "", appName: "Notes",
            customTitle: example.title, searchText: example.text, contentLength: payload.count,
            tagId: example.tagId, uniqueId: example.id, itemType: .text
        )
        guard await manager.insert(item: item, scheduleSemanticEmbedding: false) > 0 else {
            throw BenchError("could not insert search quality row \(example.id)")
        }
    }
    manager.reinitialize()
    guard await waitForEmbeddings(dbPath: dbPath, timeout: 20),
          let titleVector = await SemanticSearchService.shared.queryVector(for: titleQuery) else {
        throw BenchError("search quality requires the built-in semantic index and query embedding")
    }
    let globalCandidates = await manager.searchVecCandidates(queryVector: titleVector, limit: 5)
    let taggedCandidates = await manager.searchVecCandidates(queryVector: titleVector, limit: 5, tagId: titleOnlyTag)
    guard !globalCandidates.isEmpty, taggedCandidates.isEmpty else {
        throw BenchError("search quality fixture requires a populated vector index and zero vectors in the title-only tag")
    }

    let store = DeckDataStore.shared
    func search(_ keyword: String, tagId: Int = -1) async -> AIClipboardSearchResult? {
        await store.searchItemsForAI(
            keyword: keyword, typeFilter: nil, tagId: tagId, ruleFilters: .init(),
            preferredMode: .semantic, useAutoMode: false, limit: 5
        )
    }

    func checkRanking(_ keyword: String, relevant: [String], decoy: String, language: String) async throws {
        let result = await search(keyword)
        let ranked = result?.items.map(\.uniqueId) ?? []
        let decoyRank = ranked.firstIndex(of: decoy) ?? ranked.count
        guard result?.usedMode == .semantic, relevant.allSatisfy({ id in
            ranked.firstIndex(of: id).map { $0 < decoyRank } ?? false
        }) else {
            throw BenchError("search quality \(language) expected \(relevant) before \(decoy); top five \(ranked)")
        }
        print("MEMOPT_SEARCH_QUALITY \(language) top5=\(ranked.joined(separator: ","))")
    }
    try await checkRanking(englishQuery, relevant: ["en-literal", "en-paraphrase"], decoy: "en-decoy", language: "en")
    // Check Apple's assets independently so a regression in Deck's vector pipeline still fails.
    let hasChineseEmbedding = NLEmbedding.wordEmbedding(for: .simplifiedChinese) != nil
        || NLEmbedding.sentenceEmbedding(for: .simplifiedChinese) != nil
    if hasChineseEmbedding {
        try await checkRanking(chineseQuery, relevant: ["zh-paraphrase"], decoy: "zh-decoy", language: "zh")
    } else {
        let fallback = await search(chineseQuery)
        guard fallback?.usedMode == .semantic, fallback?.items.map(\.uniqueId) == ["zh-literal"] else {
            throw BenchError("Chinese search without Apple embeddings did not return the literal match")
        }
        print("MEMOPT_SEARCH_QUALITY zh fallback=zh-literal (Apple embeddings unavailable)")
    }

    let regex = await search("/alpha[a-z]*needle/")
    guard regex?.usedMode == .regex, regex?.items.map(\.uniqueId) == ["regex-match"] else {
        throw BenchError("explicit regex did not override the semantic preference")
    }
    let tagged = await search(titleQuery, tagId: titleOnlyTag)
    guard tagged?.usedMode == .semantic, let items = tagged?.items, items.count == 1,
          items[0].uniqueId == "title-only", items[0].searchText.isEmpty else {
        throw BenchError("semantic search did not return the title-only item in a tag without vectors")
    }
    print("MEMOPT_SEARCH_QUALITY_OK regex=regex-match tag=title-only")
}

// MARK: - Graded relevance through the panel search pipeline

private struct SearchRelevanceCorpus: Decodable {
    struct Document: Decodable {
        let id: String
        let text: String
        let app: String?
        let type: ClipItemType?
        let tag: Int?
        let title: String?
    }

    struct Query: Codable {
        let id: String
        let category: String
        let text: String
        let grades: [String: Int]
        let exact: [String]?
        let app: String?
        let type: ClipItemType?
        let tag: Int?

        var isRegex: Bool { text.count > 2 && text.hasPrefix("/") && text.hasSuffix("/") }

        @MainActor
        func includes(_ document: Document) -> Bool {
            if let type, type != (document.type ?? .text) { return false }
            if let tag, tag != (document.tag ?? -1) { return false }
            if let app {
                let query = SearchRuleParser.normalizeAppQuery(app)
                let source = SearchRuleParser.normalizeAppName(document.app ?? "Notes")
                return source.withSpaces.contains(query.withSpaces) || source.noSpaces.contains(query.noSpaces)
            }
            return true
        }
    }

    let version: Int
    let documents: [Document]
    let queries: [Query]

    @MainActor
    func validatedDocuments() throws -> [String: Document] {
        let documentIDs = Set(documents.map(\.id))
        let queryIDs = Set(queries.map(\.id))
        guard version == 1, !documents.isEmpty, !queries.isEmpty,
              documentIDs.count == documents.count, queryIDs.count == queries.count,
              !documentIDs.contains(""), !queryIDs.contains("") else {
            throw BenchError("relevance fixture has invalid version or duplicate or empty IDs")
        }
        let byID = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0) })
        for query in queries {
            let exact = query.exact ?? []
            guard !query.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !query.category.isEmpty,
                  !query.grades.isEmpty || query.exact == [],
                  !query.isRegex || query.exact != nil,
                  query.grades.values.allSatisfy({ (1...3).contains($0) }),
                  Set(exact).count == exact.count,
                  query.grades.keys.allSatisfy({ byID[$0].map(query.includes) == true }),
                  exact.allSatisfy({ byID[$0].map(query.includes) == true }) else {
                throw BenchError("relevance fixture has invalid judgments for \(query.id)")
            }
        }
        return byID
    }
}

private struct SearchRelevanceReport: Encodable {
    struct Scores: Encodable {
        let ndcg_at_5: Double
        let mrr_at_5: Double
        let recall_at_5: Double

        init(rankedIDs: [String], grades: [String: Int]) {
            func discountedGain(_ scores: [Int]) -> Double {
                scores.enumerated().reduce(0.0) { total, pair in
                    total + Double((1 << pair.element) - 1) / log2(Double(pair.offset + 2))
                }
            }
            let retrieved = rankedIDs.prefix(5).map { grades[$0, default: 0] }
            let ideal = discountedGain(Array(grades.values.sorted(by: >).prefix(5)))
            ndcg_at_5 = ideal > 0 ? discountedGain(retrieved) / ideal : 0
            mrr_at_5 = retrieved.firstIndex(where: { $0 > 0 }).map { 1 / Double($0 + 1) } ?? 0
            recall_at_5 = grades.isEmpty ? 0 : Double(retrieved.count(where: { $0 > 0 })) / Double(grades.count)
        }

        init(meanOf scores: [Scores]) {
            let count = Double(scores.count)
            ndcg_at_5 = scores.reduce(0) { $0 + $1.ndcg_at_5 } / count
            mrr_at_5 = scores.reduce(0) { $0 + $1.mrr_at_5 } / count
            recall_at_5 = scores.reduce(0) { $0 + $1.recall_at_5 } / count
        }
    }

    struct Evaluation: Encodable {
        let query: SearchRelevanceCorpus.Query
        let mode: SearchMode
        let query_vector_dimensions: Int?
        let ranked_ids: [String]
        let scores: Scores?
    }

    struct Summary: Encodable {
        let mode: SearchMode
        let category: String?
        let judged_queries: Int
        let mean_scores: Scores
    }

    let corpus_version: Int
    let corpus_sha256: String
    let os_version: String
    let embedding_model: String
    let embedded_documents: Int64
    let documents: Int
    let evaluations: [Evaluation]
    let summaries: [Summary]
}

@MainActor
private func measureSearchRelevance(
    manager: DeckSQLManager, dbPath: String, fixture: String, storage: String
) async throws {
    guard !fixture.isEmpty, dbCounts(dbPath).items == 0 else {
        throw BenchError("search relevance requires DECK_MEMOPT_FIXTURE and an empty database")
    }
    let bytes = try Data(contentsOf: URL(fileURLWithPath: fixture))
    let corpus = try JSONDecoder().decode(SearchRelevanceCorpus.self, from: bytes)
    let documents = try corpus.validatedDocuments()
    for (offset, document) in corpus.documents.enumerated() {
        let payload = Data(document.text.utf8)
        let type = document.type ?? .text
        let item = ClipboardItem(
            pasteboardType: type == .url ? .publicURL : .string,
            data: payload, previewData: nil, timestamp: Corpus.baseTimestamp / 1_000 - Int64(offset),
            appPath: "", appName: document.app ?? "Notes", customTitle: document.title,
            searchText: document.text, contentLength: payload.count, tagId: document.tag ?? -1,
            uniqueId: document.id, itemType: type
        )
        guard await manager.insert(item: item, scheduleSemanticEmbedding: false) > 0 else {
            throw BenchError("could not insert relevance document \(document.id)")
        }
    }
    manager.reinitialize()
    guard await waitForEmbeddings(dbPath: dbPath, timeout: 30),
          let db = RawSQLite(path: dbPath),
          let embedded = db.int64("SELECT COUNT(*) FROM ClipboardHistory_embedding WHERE LENGTH(embedding) > 0"),
          embedded == Int64(documents.count) else {
        throw BenchError("search relevance requires native vectors for every fixture document")
    }

    let store = DeckDataStore.shared
    store.setPanelActive(true)
    defer { store.setPanelActive(false) }
    let modes: [SearchMode] = [.exact, .mixed, .semantic]
    var testedIndexDimensions: Set<Int> = []
    var evaluations: [SearchRelevanceReport.Evaluation] = []
    for query in corpus.queries {
        let vector = query.isRegex ? nil : await SemanticSearchService.shared.queryVector(for: query.text)
        if let vector, testedIndexDimensions.insert(vector.count).inserted {
            let candidates = await manager.searchVecCandidates(queryVector: vector, limit: 5)
            guard !candidates.isEmpty else {
                throw BenchError("native vector index returned no candidates for \(vector.count) dimensions")
            }
        }
        for mode in modes {
            let rankedIDs = try await relevanceSearch(query, mode: mode, store: store)
            guard Set(rankedIDs).count == rankedIDs.count,
                  rankedIDs.allSatisfy({ documents[$0].map(query.includes) == true }) else {
                throw BenchError("\(mode.rawValue) search returned duplicate or out-of-scope item for \(query.id)")
            }
            if let exact = query.exact, mode == .exact || query.isRegex, rankedIDs != exact {
                throw BenchError("\(mode.rawValue) search expected \(exact) for \(query.id), got \(rankedIDs)")
            }
            evaluations.append(.init(
                query: query, mode: mode, query_vector_dimensions: vector?.count, ranked_ids: rankedIDs,
                scores: query.grades.isEmpty ? nil : .init(rankedIDs: rankedIDs, grades: query.grades)
            ))
        }
    }
    guard testedIndexDimensions.contains(300), testedIndexDimensions.contains(512) else {
        throw BenchError("expected native Chinese 300D and English 512D query vectors; saw \(testedIndexDimensions.sorted())")
    }

    let categories: [String?] = [nil] + Set(corpus.queries.map(\.category)).sorted().map(Optional.some)
    let summaries: [SearchRelevanceReport.Summary] = modes.flatMap { mode in
        categories.compactMap { category in
            let scores = evaluations.compactMap { evaluation in
                evaluation.mode == mode && (category == nil || evaluation.query.category == category)
                    ? evaluation.scores : nil
            }
            guard !scores.isEmpty else { return nil }
            return .init(mode: mode, category: category, judged_queries: scores.count, mean_scores: .init(meanOf: scores))
        }
    }
    let report = SearchRelevanceReport(
        corpus_version: corpus.version,
        corpus_sha256: SHA256Hex(String(decoding: bytes, as: UTF8.self)),
        os_version: ProcessInfo.processInfo.operatingSystemVersionString,
        embedding_model: SemanticSearchService.embeddingModelVersion,
        embedded_documents: embedded, documents: documents.count,
        evaluations: evaluations, summaries: summaries
    )
    let output = URL(fileURLWithPath: storage, isDirectory: true).appendingPathComponent("search-relevance.json")
    try JSONEncoder.pretty.encode(report).write(to: output, options: .atomic)
    print("MEMOPT_SEARCH_RELEVANCE \(output.path)")
}

@MainActor
private func relevanceSearch(
    _ query: SearchRelevanceCorpus.Query, mode: SearchMode, store: DeckDataStore
) async throws -> [String] {
    var published: UInt64?
    store.benchmarkSearchEvent = { event, serial in
        if case .published = event { published = serial }
    }
    defer { store.benchmarkSearchEvent = nil }
    var rules = SearchRuleFilters()
    if let app = query.app { rules.appNames = [app] }
    store.search(
        keyword: query.text, typeFilter: query.type.map { [$0.rawValue] }, tagId: query.tag ?? -1,
        ruleFilters: rules, searchMode: mode
    )
    let serial = store.searchSerial
    guard await wait(5, { store.appliedSearchSerial == serial }),
          published == serial, store.searchSerial == serial, !store.isLoading else {
        throw BenchError("\(mode.rawValue) search did not publish \(query.id)")
    }
    return store.items.map(\.uniqueId)
}

// MARK: - Interactive search (headless view-model entry)

private struct InteractiveSample: Encodable {
    var keyword: String
    var input_count: Int
    var dispatched_searches: Int
    var stale_publications_after_final_input: Int
    var first_input_to_results_ms: Double
    var final_input_to_dispatch_ms: Double
    var dispatch_to_results_ms: Double
    var final_input_to_results_ms: Double
    var results_to_search_tasks_finished_ms: Double
    var result_count: Int
    var first_page_sha256: String
    var resources: [String: UInt64]
}

private struct InteractivePhase: Encodable {
    struct Percentiles: Encodable {
        var p50: Double
        var p95: Double

        init(_ values: [Double]) {
            let sorted = values.sorted()
            p50 = sorted[Int(ceil(Double(sorted.count) * 0.50)) - 1]
            p95 = sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1]
        }
    }

    var name: String
    var samples: [InteractiveSample]
    var first_input_to_results_ms: Percentiles
    var final_input_to_dispatch_ms: Percentiles
    var dispatch_to_results_ms: Percentiles
    var final_input_to_results_ms: Percentiles
    var results_to_search_tasks_finished_ms: Percentiles

    init(_ name: String, samples: [InteractiveSample]) {
        self.name = name
        self.samples = samples
        first_input_to_results_ms = Percentiles(samples.map(\.first_input_to_results_ms))
        final_input_to_dispatch_ms = Percentiles(samples.map(\.final_input_to_dispatch_ms))
        dispatch_to_results_ms = Percentiles(samples.map(\.dispatch_to_results_ms))
        final_input_to_results_ms = Percentiles(samples.map(\.final_input_to_results_ms))
        results_to_search_tasks_finished_ms = Percentiles(samples.map(\.results_to_search_tasks_finished_ms))
    }
}

private struct InteractiveReport: Encodable {
    struct IdleMaintenance: Encodable {
        var elapsed_ms: Double
        var resources: [String: UInt64]
    }

    var run: String
    var search_mode: String
    var fixture_item_count: Int
    var persistence_sha256: String
    var phases: [InteractivePhase]
    var idle_maintenance: IdleMaintenance
}

private func interactiveSearchMode() throws -> SearchMode {
    // The argument domain is process local. Keep production preferences read-only.
    let arguments = ProcessInfo.processInfo.arguments
    guard let modeOption = arguments.firstIndex(of: "-\(PrefKey.searchMode.rawValue)"),
          let rawMode = arguments.dropFirst(modeOption + 1).first,
          let mode = SearchMode(rawValue: rawMode),
          [.exact, .mixed, .semantic].contains(mode), DeckUserDefaults.searchMode == mode else {
        throw BenchError("search benchmark requires -searchMode exact, mixed or semantic")
    }
    return mode
}

private struct ColdOpenLoadReport: Encodable {
    var run: String
    var search_mode: String
    var fixture_item_count: Int
    var isolated_setup_ms: Double
    var panel_request_to_data_ms: Double
    var launch_callback_to_panel_data_ms: Double
    var first_page_count: Int
    var first_page_sha256: String
    var cold_resources: [String: UInt64]
    var mixed_elapsed_ms: Double
    var completed_searches_per_second: Double
    var completed_title_updates_per_second: Double
    var mixed_searches: InteractivePhase
    var title_update_ms: InteractivePhase.Percentiles
    var mixed_resources: [String: UInt64]
    var persistence_sha256: String
}

@MainActor
private func openColdPanel(store: DeckDataStore) async throws -> UInt64 {
    guard store.items.isEmpty, !store.isPanelActive else {
        throw BenchError("cold-open-load requires a fresh process")
    }
    store.notePanelWillPresent()
    store.primePresentationCacheIfNeeded()
    store.prepareInitialData(commitWhenReady: true)
    store.setPanelActive(true)

    let (changes, notify) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let timeout = Task {
        do {
            try await Task.sleep(for: .seconds(10))
            notify.finish()
        } catch { }
    }
    defer {
        timeout.cancel()
        notify.finish()
    }

    var updates = changes.makeAsyncIterator()
    while store.items.isEmpty || store.isPreparingInitialPresentation {
        withObservationTracking {
            _ = store.items
            _ = store.isPreparingInitialPresentation
        } onChange: {
            notify.yield(())
        }
        guard await updates.next() != nil else {
            throw BenchError("cold panel timed out before publishing history from the cloned database")
        }
    }
    return DispatchTime.now().uptimeNanoseconds
}

@MainActor
private func runColdOpenLoad(
    manager: DeckSQLManager, dbPath: String, active: MemOptIsolation.Active, storage: String,
    startup: MemOptBenchmark.StartupProbe, setupFinished: UInt64
) async throws {
    let mode = try interactiveSearchMode()
    let store = DeckDataStore.shared
    let panelRequested = DispatchTime.now().uptimeNanoseconds
    let panelReady = try await openColdPanel(store: store)
    // An external launcher can measure spawn-to-data from this unbuffered marker.
    print("MEMOPT_FIRST_PAGE \(store.items.count)")
    let coldResources = try SearchProcessUsage.sample().delta(since: startup.usage)
    let firstPageCount = store.items.count
    let firstPageHash = SHA256Hex(canonicalText(store.items))

    let markerURL = URL(fileURLWithPath: active.fixture, isDirectory: true).appendingPathComponent("marker.json")
    let marker = try JSONDecoder().decode(FixtureMarker.self, from: Data(contentsOf: markerURL))
    guard marker.version == Corpus.version, marker.count > 0, let db = RawSQLite(path: dbPath),
          db.int64("SELECT COUNT(*) FROM ClipboardHistory") == Int64(marker.count) else {
        throw BenchError("cold-open-load fixture marker or database count mismatch")
    }
    if mode == .semantic, db.int64("SELECT COUNT(*) FROM ClipboardHistory_embedding") != Int64(marker.count) {
        throw BenchError("cold-open-load semantic fixture must already have embeddings for every row")
    }

    let writeCount = 24
    var writeIDs: [Int64] = []
    try db.stream("SELECT id FROM ClipboardHistory WHERE custom_title IS NULL ORDER BY id DESC LIMIT \(writeCount)") {
        writeIDs.append(sqlite3_column_int64($0, 0))
    }
    guard writeIDs.count == writeCount else { throw BenchError("cold-open-load fixture lacks untitled rows") }
    let titles = writeIDs.indices.map { "memopt workload marker \($0)" }
    let keywords = ["alphaneedle", "banana smoothie", "香蕉牛奶"]
    let viewModel = DeckViewModel.shared
    var searches: [InteractiveSample] = []
    var writeTimes: [Double] = []
    let beforeLoad = try SearchProcessUsage.sample()
    let loadStarted = DispatchTime.now().uptimeNanoseconds
    for (index, id) in writeIDs.enumerated() {
        let title = titles[index]
        var write: Task<Double, Never>?
        searches.append(try await sampleInteractiveSearch(
            store: store, viewModel: viewModel, inputs: [(.zero, keywords[index % keywords.count])],
            onDispatch: {
                guard write == nil else { return }
                write = Task {
                    let start = DispatchTime.now().uptimeNanoseconds
                    await manager.updateCustomTitle(id: id, customTitle: title)
                    return elapsedMillis(since: start)
                }
            }
        ))
        guard let write else { throw BenchError("cold-open-load title update did not dispatch") }
        writeTimes.append(await write.value)
    }
    let loadElapsed = elapsedMillis(since: loadStarted)
    let loadResources = try SearchProcessUsage.sample().delta(since: beforeLoad)

    for (index, id) in writeIDs.enumerated() {
        guard db.text("SELECT custom_title FROM ClipboardHistory WHERE id = \(id)") == titles[index] else {
            throw BenchError("cold-open-load title update for row \(id) did not persist")
        }
        await manager.updateCustomTitle(id: id, customTitle: nil)
    }
    guard db.text("PRAGMA quick_check") == "ok" else { throw BenchError("cold-open-load quick_check failed") }
    let persistence = try persistenceDigest(dbPath: dbPath)
    guard persistence == marker.persistence else { throw BenchError("cold-open-load did not restore fixture persistence") }

    let report = ColdOpenLoadReport(
        run: active.run, search_mode: mode.rawValue, fixture_item_count: marker.count,
        isolated_setup_ms: millis(from: startup.setupStarted, to: setupFinished),
        panel_request_to_data_ms: millis(from: panelRequested, to: panelReady),
        launch_callback_to_panel_data_ms: millis(from: startup.callbackStarted, to: panelReady),
        first_page_count: firstPageCount, first_page_sha256: firstPageHash, cold_resources: coldResources,
        mixed_elapsed_ms: loadElapsed, completed_searches_per_second: Double(searches.count) * 1_000 / loadElapsed,
        completed_title_updates_per_second: Double(writeTimes.count) * 1_000 / loadElapsed,
        mixed_searches: InteractivePhase("search_and_title_updates", samples: searches),
        title_update_ms: InteractivePhase.Percentiles(writeTimes), mixed_resources: loadResources,
        persistence_sha256: persistence
    )
    let outputURL = URL(fileURLWithPath: storage, isDirectory: true).appendingPathComponent("cold-open-load.json")
    try JSONEncoder.pretty.encode(report).write(to: outputURL, options: .atomic)
    print("MEMOPT_COLD_OPEN_LOAD \(outputURL.path)")
}

@MainActor
private func runInteractive(
    manager: DeckSQLManager, dbPath: String, active: MemOptIsolation.Active, storage: String
) async throws {
    let mode = try interactiveSearchMode()
    let marker = try await prepareFixture(manager: manager, dbPath: dbPath, active: active)
    let store = DeckDataStore.shared
    let viewModel = DeckViewModel.shared
    store.setPanelActive(true)
    let keywords = ["alphaneedle", "banana smoothie", "香蕉牛奶"]
    var nextIndex = 0
    var hashes: [String: String] = [:]

    func runPhase(
        _ name: String, _ count: Int, inputsFor: (String) -> [(delay: Duration, keyword: String)]
    ) async throws -> InteractivePhase {
        print("MEMOPT_PROGRESS interactive_\(name)")
        var samples: [InteractiveSample] = []
        for _ in 0..<count {
            let keyword = keywords[nextIndex % keywords.count]
            nextIndex += 1
            let sample = try await sampleInteractiveSearch(
                store: store, viewModel: viewModel, inputs: inputsFor(keyword)
            )
            if let expected = hashes[keyword], expected != sample.first_page_sha256 {
                throw BenchError("interactive result for \(keyword) changed during \(name)")
            }
            hashes[keyword] = sample.first_page_sha256
            samples.append(sample)
        }
        return InteractivePhase(name, samples: samples)
    }

    let first = try await runPhase("first_query", 1) { [(.zero, $0)] }
    let warm = try await runPhase("warm_queries", 20) { [(.zero, $0)] }
    let rapid = try await runPhase("rapid_typing", 12) { keyword in
        [(.zero, String(keyword.prefix(1))), (.milliseconds(25), String(keyword.prefix(2))), (.milliseconds(25), keyword)]
    }
    // Allow the miss to dispatch before sending the intended query. On the baseline
    // this overlaps the inline fuzzy fallback delay and the next input's debounce.
    let overlap = try await runPhase("overlapping_queries", 12) { [(.zero, "alphneedle"), (.milliseconds(245), $0)] }
    let idleBefore = try SearchProcessUsage.sample()
    let idleStarted = DispatchTime.now().uptimeNanoseconds
    try await Task.sleep(for: .milliseconds(1_200))
    let idle = InteractiveReport.IdleMaintenance(
        elapsed_ms: elapsedMillis(since: idleStarted), resources: try SearchProcessUsage.sample().delta(since: idleBefore)
    )
    let persistence = try persistenceDigest(dbPath: dbPath)
    guard persistence == marker.persistence else {
        throw BenchError("interactive changed fixture persistence: \(marker.persistence) -> \(persistence)")
    }

    let report = InteractiveReport(
        run: active.run, search_mode: mode.rawValue, fixture_item_count: marker.count,
        persistence_sha256: persistence, phases: [first, warm, rapid, overlap], idle_maintenance: idle
    )
    let outputURL = URL(fileURLWithPath: storage, isDirectory: true).appendingPathComponent("interactive.json")
    try JSONEncoder.pretty.encode(report).write(to: outputURL, options: .atomic)
    print("MEMOPT_INTERACTIVE \(outputURL.path)")
}

@MainActor
private func runPublicationRace(manager: DeckSQLManager, dbPath: String, active: MemOptIsolation.Active) async throws {
    _ = try interactiveSearchMode()
    let marker = try await prepareFixture(manager: manager, dbPath: dbPath, active: active)
    let store = DeckDataStore.shared
    let viewModel = DeckViewModel.shared
    store.setPanelActive(true)
    let previousKeyword = "alphaneedle"
    let latestKeyword = "banana smoothie"
    let reference = try await sampleInteractiveSearch(
        store: store, viewModel: viewModel, inputs: [(.zero, latestKeyword)]
    )

    let (changes, notify) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    var previous: UInt64?
    var latest: UInt64?
    var published: Set<UInt64> = []
    var finished: Set<UInt64> = []
    var releasePrevious: CheckedContinuation<Void, Never>?
    store.benchmarkSearchEvent = { event, serial in
        switch event {
        case .started(let keyword):
            if keyword == previousKeyword { previous = serial }
            if keyword == latestKeyword { latest = serial }
        case .published:
            published.insert(serial)
        case .finished:
            finished.insert(serial)
        }
        notify.yield(())
    }
    store.benchmarkBeforeSearchPublication = { serial in
        guard serial == previous else { return }
        await withCheckedContinuation { continuation in
            releasePrevious = continuation
            notify.yield(())
        }
    }
    let timeout = Task {
        do {
            try await Task.sleep(for: .seconds(10))
            notify.finish()
        } catch { }
    }
    defer {
        timeout.cancel()
        store.benchmarkSearchEvent = nil
        store.benchmarkBeforeSearchPublication = nil
        releasePrevious?.resume()
        notify.finish()
    }

    viewModel.query = previousKeyword
    viewModel.onSearchChanged()
    for await _ in changes {
        guard let previous else { continue }
        guard !published.contains(previous) else {
            throw BenchError("previous search \(previous) published while superseded")
        }
        if let gate = releasePrevious {
            releasePrevious = nil
            viewModel.query = latestKeyword
            viewModel.onSearchChanged()
            gate.resume()
        }
        if let latest, finished.contains(previous), finished.contains(latest) {
            let firstPage = SHA256Hex(canonicalText(store.items))
            guard published == [latest], store.searchSerial == latest, store.appliedSearchSerial == latest,
                  !store.isLoading, firstPage == reference.first_page_sha256 else {
                throw BenchError("latest search \(latest) did not publish the reference page")
            }
            guard try persistenceDigest(dbPath: dbPath) == marker.persistence else {
                throw BenchError("publication race changed fixture persistence")
            }
            let generation = manager.currentStorageGeneration
            store.benchmarkBeforeSearchPublication = { _ in manager.reinitialize() }
            store.search(keyword: previousKeyword, typeFilter: nil, tagId: -1, ruleFilters: .init(), searchMode: .semantic)
            let staleSerial = store.searchSerial
            guard await wait(10, { store.appliedSearchSerial == staleSerial }),
                  manager.currentStorageGeneration != generation,
                  !published.contains(staleSerial),
                  store.lastSearchContext == nil, !store.isSearchCacheActive, !store.hasMoreData,
                  SHA256Hex(canonicalText(store.items)) == firstPage else {
                throw BenchError("a search from before database reopen replaced the published page")
            }
            print("MEMOPT_PUBLICATION_RACE_OK previous=\(previous) latest=\(latest) page=\(firstPage)")
            return
        }
    }
    throw BenchError("publication race timed out waiting for both tasks")
}

private struct InteractiveEvent: Sendable {
    var event: DeckDataStore.BenchmarkSearchEvent
    var serial: UInt64
    var time: UInt64
}

@MainActor
private func runSubmittedSearch(
    manager: DeckSQLManager, dbPath: String, active: MemOptIsolation.Active, storage: String
) async throws {
    _ = try interactiveSearchMode()
    let marker = try await prepareFixture(manager: manager, dbPath: dbPath, active: active)
    let store = DeckDataStore.shared
    let viewModel = DeckViewModel.shared
    store.setPanelActive(true)
    let keywords = ["alphaneedle", "banana smoothie", "香蕉牛奶"]
    let pairCount = 12
    var scheduled: [InteractiveSample] = []
    var submitted: [InteractiveSample] = []
    for index in 0..<pairCount {
        let keyword = keywords[index % keywords.count]
        for submit in index.isMultiple(of: 2) ? [false, true] : [true, false] {
            viewModel.resetSearchState()
            let sample = try await sampleInteractiveSearch(
                store: store, viewModel: viewModel, inputs: [(.zero, keyword)], submit: submit
            )
            let serial = store.searchSerial
            viewModel.flushPendingSearch()
            guard !viewModel.hasPendingSearch, store.searchSerial == serial,
                  sample.dispatched_searches == 1, sample.stale_publications_after_final_input == 0 else {
                throw BenchError("a repeated submit dispatched or published extra search work")
            }
            if submit { submitted.append(sample) } else { scheduled.append(sample) }
        }
    }
    guard scheduled.map(\.first_page_sha256) == submitted.map(\.first_page_sha256),
          try persistenceDigest(dbPath: dbPath) == marker.persistence else {
        throw BenchError("submitting a queued search changed its results or persistence")
    }

    viewModel.resetSearchState()
    let unchangedPage = store.historySelectionUpdate
    let lastKeyword = keywords[(pairCount - 1) % keywords.count]
    _ = try await sampleInteractiveSearch(
        store: store, viewModel: viewModel, inputs: [(.zero, lastKeyword)], submit: true
    )
    let republishedPage = store.historySelectionUpdate
    guard unchangedPage.items.count > 1, unchangedPage.items == republishedPage.items,
          unchangedPage != republishedPage, republishedPage.searchPublication == store.searchSerial else {
        throw BenchError("equal result rows failed to signal a new selection update")
    }

    store.resetToDefault()
    let deadline = ContinuousClock.now + .seconds(5)
    while store.isSearchResultPending, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(2))
    }
    guard !store.isSearchResultPending, store.lastChangeType == .reset,
          store.searchPublicationSerial == store.searchSerial,
          store.searchPublicationSerial != republishedPage.searchPublication else {
        throw BenchError("clearing search failed to publish a new selection update")
    }

    let phases = [InteractivePhase("ordinary_input", samples: scheduled), InteractivePhase("submit", samples: submitted)]
    let output = URL(fileURLWithPath: storage, isDirectory: true).appendingPathComponent("submitted-search.json")
    try JSONEncoder.pretty.encode(phases).write(to: output, options: .atomic)
    print("MEMOPT_SUBMITTED_SEARCH \(output.path)")
}

@MainActor
private func sampleInteractiveSearch(
    store: DeckDataStore, viewModel: DeckViewModel, inputs: [(delay: Duration, keyword: String)],
    submit: Bool = false,
    onDispatch: (() -> Void)? = nil
) async throws -> InteractiveSample {
    guard let finalKeyword = inputs.last?.keyword else { throw BenchError("interactive input missing") }
    let (events, continuation) = AsyncStream<InteractiveEvent>.makeStream()
    store.benchmarkSearchEvent = { event, serial in
        continuation.yield(InteractiveEvent(event: event, serial: serial, time: DispatchTime.now().uptimeNanoseconds))
        if case .started(let keyword) = event, keyword == finalKeyword { onDispatch?() }
    }
    defer {
        store.benchmarkSearchEvent = nil
        continuation.finish()
    }

    let usageBefore = try SearchProcessUsage.sample()
    let firstInput = DispatchTime.now().uptimeNanoseconds
    var finalInput = firstInput
    for (delay, keyword) in inputs {
        if delay > .zero { try await Task.sleep(for: delay) }
        finalInput = DispatchTime.now().uptimeNanoseconds
        viewModel.query = keyword
        viewModel.onSearchChanged()
        if submit {
            let serial = store.searchSerial
            viewModel.flushPendingSearch()
            guard store.searchSerial != serial, viewModel.hasPendingSearch else {
                throw BenchError("submitted search did not dispatch immediately")
            }
            viewModel.flushPendingSearch()
        }
    }

    let timeout = Task {
        do {
            try await Task.sleep(for: .seconds(10))
            continuation.finish()
        } catch { }
    }
    defer { timeout.cancel() }

    var dispatched: Set<UInt64> = []
    var pending: Set<UInt64> = []
    var finalSearch: UInt64?
    var dispatchedAt: UInt64?
    var publishedAt: UInt64?
    var stalePublications = 0
    for await stamp in events {
        switch stamp.event {
        case .started(let keyword):
            dispatched.insert(stamp.serial)
            pending.insert(stamp.serial)
            if stamp.time >= finalInput, keyword == finalKeyword {
                finalSearch = stamp.serial
                dispatchedAt = stamp.time
            }
        case .published:
            if stamp.serial == finalSearch {
                publishedAt = stamp.time
            } else if stamp.time >= finalInput {
                stalePublications += 1
            }
        case .finished:
            pending.remove(stamp.serial)
        }
        if pending.isEmpty, let finalSearch, let dispatchedAt {
            guard let publishedAt, store.searchSerial == finalSearch,
                  store.appliedSearchSerial == finalSearch, !store.isLoading, !store.items.isEmpty else {
                throw BenchError("interactive final query \(finalKeyword) was not published with results")
            }
            let resources = try SearchProcessUsage.sample().delta(since: usageBefore)
            return InteractiveSample(
                keyword: finalKeyword, input_count: inputs.count, dispatched_searches: dispatched.count,
                stale_publications_after_final_input: stalePublications,
                first_input_to_results_ms: millis(from: firstInput, to: publishedAt),
                final_input_to_dispatch_ms: millis(from: finalInput, to: dispatchedAt),
                dispatch_to_results_ms: millis(from: dispatchedAt, to: publishedAt),
                final_input_to_results_ms: millis(from: finalInput, to: publishedAt),
                results_to_search_tasks_finished_ms: millis(from: publishedAt, to: stamp.time),
                result_count: store.items.count, first_page_sha256: SHA256Hex(canonicalText(store.items)),
                resources: resources
            )
        }
    }
    throw BenchError("interactive timed out awaiting final query \(finalKeyword)")
}

private struct SearchProcessUsage {
    var info: rusage_info_v6
    private static let machNanosecondsPerTick: Double = {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return Double(timebase.numer) / Double(timebase.denom)
    }()

    static func sample() throws -> SearchProcessUsage {
        var usage = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        guard status == 0 else { throw BenchError("proc_pid_rusage failed: errno \(errno)") }
        return SearchProcessUsage(info: usage)
    }

    func delta(since before: SearchProcessUsage) -> [String: UInt64] {
        let base = before.info
        return [
            "cpu_user_ns": Self.nanoseconds(forMachTicks: info.ri_user_time - base.ri_user_time),
            "cpu_system_ns": Self.nanoseconds(forMachTicks: info.ri_system_time - base.ri_system_time),
            "retired_instructions": info.ri_instructions - base.ri_instructions,
            "cpu_cycles": info.ri_cycles - base.ri_cycles,
            "disk_read_bytes": info.ri_diskio_bytesread - base.ri_diskio_bytesread,
            "disk_write_bytes": info.ri_diskio_byteswritten - base.ri_diskio_byteswritten,
            "logical_write_bytes": info.ri_logical_writes - base.ri_logical_writes,
            "package_idle_wakeups": info.ri_pkg_idle_wkups - base.ri_pkg_idle_wkups,
            "interrupt_wakeups": info.ri_interrupt_wkups - base.ri_interrupt_wkups,
            "process_energy_nj": info.ri_energy_nj - base.ri_energy_nj,
            "physical_footprint_before_bytes": base.ri_phys_footprint,
            "physical_footprint_after_bytes": info.ri_phys_footprint
        ]
    }

    private static func nanoseconds(forMachTicks ticks: UInt64) -> UInt64 {
        UInt64((Double(ticks) * machNanosecondsPerTick).rounded())
    }
}

// MARK: - Scenarios

@MainActor
private func measureLoad(store: DeckDataStore) async throws -> ScenarioReport {
    print("MEMOPT_PROGRESS load")
    return try await measure(name: "load") {
        var samples: [Double] = []
        for _ in 0..<3 {
            store.setPanelActive(false)
            store.setPanelActive(true)
            let started = DispatchTime.now().uptimeNanoseconds
            await store.loadInitialData()
            for _ in 0..<12 {
                guard store.hasMoreData || store.items.count < Const.pageSize else { break }
                let generation = store.historyLoadGeneration
                store.loadNextPage()
                _ = await wait(30) {
                    store.historyLoadGeneration != generation || (!store.isLoading && !store.hasMoreData)
                }
            }
            samples.append(elapsedMillis(since: started))
        }
        malloc_zone_pressure_relief(malloc_default_zone(), 0)
        let snap = MemoryProbe.sample()
        PanelMemoryHold.shared.sample = snap
        if let sampler = PanelMemoryHold.shared.sampler {
            let peak = sampler.checkpoint()
            PanelMemoryHold.shared.peakPhys = max(peak.phys, snap.phys)
            PanelMemoryHold.shared.peakRSS = max(peak.rss, snap.rss)
        }
        return (samples, canonicalText(store.items), store.items.count)
    }
}

@MainActor
private func measureSearch(
    store: DeckDataStore,
    name: String,
    mode: SearchMode,
    keyword: String
) async throws -> ScenarioReport {
    print("MEMOPT_PROGRESS \(name)")
    return try await measure(name: name) {
        store.setPanelActive(true)
        var samples: [Double] = []
        for iteration in 0..<4 {
            let started = DispatchTime.now().uptimeNanoseconds
            _ = await store.searchItemsForAI(
                keyword: keyword,
                typeFilter: nil,
                tagId: -1,
                ruleFilters: SearchRuleFilters(),
                preferredMode: mode,
                useAutoMode: false,
                limit: 50
            )
            let millis = elapsedMillis(since: started)
            if iteration > 0 {
                samples.append(millis)
            }
        }
        let (canonical, count) = try await runUISearch(store: store, keyword: keyword, mode: mode)
        return (samples, canonical, count)
    }
}

private nonisolated func searchForExtreme(mode: SearchMode, keyword: String) async {
    _ = await DeckDataStore.shared.searchItemsForAI(
        keyword: keyword,
        typeFilter: nil,
        tagId: -1,
        ruleFilters: SearchRuleFilters(),
        preferredMode: mode,
        useAutoMode: false,
        limit: 50
    )
}

@MainActor
private func measureExtreme(store: DeckDataStore, expectedFuzzy: String) async throws -> ScenarioReport {
    print("MEMOPT_PROGRESS extreme")
    let report = try await measure(name: "extreme") {
        store.setPanelActive(true)
        let started = DispatchTime.now().uptimeNanoseconds
        let batch: [(SearchMode, String)] = [
            (.exact, "alphaneedle"),
            (.mixed, "alphneedle"),
            (.regex, "alpha[a-z]*needle"),
            (.semantic, "banana smoothie")
        ]
        await withTaskGroup(of: Void.self) { group in
            for entry in batch {
                let mode = entry.0
                let keyword = entry.1
                group.addTask {
                    await searchForExtreme(mode: mode, keyword: keyword)
                }
            }
        }
        let millis = elapsedMillis(since: started)
        let (canonical, count) = try await runUISearch(store: store, keyword: "alphneedle", mode: .mixed)
        return ([millis], canonical, count)
    }
    if report.canonical_sha256 != expectedFuzzy {
        throw BenchError("extreme mixed_fuzzy diverged from serial mixed_fuzzy")
    }
    return report
}

@MainActor
private func measureMaintain(
    store: DeckDataStore,
    manager: DeckSQLManager,
    expectedExact: String
) async throws -> ScenarioReport {
    print("MEMOPT_PROGRESS maintain")
    let report = try await measure(name: "maintain") {
        let started = DispatchTime.now().uptimeNanoseconds
        manager.rebuildFTSIndex()
        let vacuumed = await manager.vacuumNow(reason: "memopt-bench")
        if !vacuumed {
            throw BenchError("benchmark vacuum failed")
        }
        await manager.shrinkMemory()
        let millis = elapsedMillis(since: started)
        return ([millis], "maintain", 0)
    }
    let (exactText, _) = try await runUISearch(store: store, keyword: "alphaneedle", mode: .exact)
    let exact = SHA256Hex(exactText)
    if exact != expectedExact {
        throw BenchError("maintain changed exact search bytes")
    }
    return report
}

@MainActor
private func runUISearch(store: DeckDataStore, keyword: String, mode: SearchMode) async throws -> (String, Int) {
    store.setPanelActive(true)
    store.search(
        keyword: keyword,
        typeFilter: nil,
        tagId: -1,
        ruleFilters: SearchRuleFilters(),
        searchMode: mode
    )
    let finished = await wait(120) { store.appliedSearchSerial == store.searchSerial }
    if !finished {
        throw BenchError("search timed out for \(keyword) mode=\(mode.rawValue)")
    }
    malloc_zone_pressure_relief(malloc_default_zone(), 0)
    let snap = MemoryProbe.sample()
    PanelMemoryHold.shared.sample = snap
    if let sampler = PanelMemoryHold.shared.sampler {
        let peak = sampler.checkpoint()
        PanelMemoryHold.shared.peakPhys = max(peak.phys, snap.phys)
        PanelMemoryHold.shared.peakRSS = max(peak.rss, snap.rss)
    }
    let total = store.benchmarkLogicalCount()
    var parts: [String] = []
    var produced = 0
    var index = 0
    while index < total {
        let end = min(index + 50, total)
        let page = await store.benchmarkMaterializeLogicalRange(index..<end)
        if !page.isEmpty {
            parts.append(canonicalText(page))
            produced += page.count
        }
        index = end
    }
    return (parts.joined(separator: "\n"), produced)
}

// MARK: - Measurement

private struct ScenarioReport: Codable {
    var name: String
    var phys_before: UInt64
    var phys_peak: UInt64
    var phys_after: UInt64
    var rss_before: UInt64
    var rss_peak: UInt64
    var rss_after: UInt64
    var malloc_in_use: UInt64
    var sqlite_mem: Int64
    var sqlite_highwater: Int64
    var latency_ms: [Double]
    var canonical_sha256: String
    var result_count: Int
}

private struct RunReport: Codable {
    var run: String
    var db_path: String
    var item_count: Int
    var embedding_count: Int
    var persistence_sha256: String
    var scenarios: [ScenarioReport]
}

nonisolated private struct MemorySample: Sendable {
    var phys: UInt64
    var rss: UInt64
    var mallocInUse: UInt64
    var sqliteMem: Int64
    var sqliteHighwater: Int64
}

nonisolated private final class PanelMemoryHold: @unchecked Sendable {
    static let shared = PanelMemoryHold()
    var sample: MemorySample?
    var peakPhys: UInt64 = 0
    var peakRSS: UInt64 = 0
    weak var sampler: PeakSampler?

    func clear() {
        sample = nil
        peakPhys = 0
        peakRSS = 0
    }
}

nonisolated private final class PeakSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var running = true
    private var phys: UInt64 = 0
    private var rss: UInt64 = 0

    func start() {
        let seed = MemoryProbe.sample()
        note(seed)
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            while let self, self.isRunning {
                self.note(MemoryProbe.sample())
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
    }

    func checkpoint() -> (phys: UInt64, rss: UInt64) {
        lock.lock()
        let phys = self.phys
        let rss = self.rss
        lock.unlock()
        return (phys, rss)
    }

    func stop(floor: MemorySample) -> (phys: UInt64, rss: UInt64) {
        lock.lock()
        running = false
        let phys = max(self.phys, floor.phys)
        let rss = max(self.rss, floor.rss)
        lock.unlock()
        Thread.sleep(forTimeInterval: 0.01)
        let tail = MemoryProbe.sample()
        return (max(phys, tail.phys), max(rss, tail.rss))
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    private func note(_ sample: MemorySample) {
        lock.lock()
        phys = max(phys, sample.phys)
        rss = max(rss, sample.rss)
        lock.unlock()
    }
}

nonisolated private enum MemoryProbe {
    static func sample() -> MemorySample {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let vmResult = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let phys = vmResult == KERN_SUCCESS ? UInt64(info.phys_footprint) : 0

        var basic = mach_task_basic_info()
        var basicCount = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.stride / MemoryLayout<integer_t>.stride)
        let basicResult = withUnsafeMutablePointer(to: &basic) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(basicCount)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &basicCount)
            }
        }
        let rss = basicResult == KERN_SUCCESS ? UInt64(basic.resident_size) : 0

        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)

        var sqliteCurrent: Int64 = 0
        var sqliteHigh: Int64 = 0
        sqlite3_status64(SQLITE_STATUS_MEMORY_USED, &sqliteCurrent, &sqliteHigh, 0)

        return MemorySample(
            phys: phys,
            rss: rss,
            mallocInUse: UInt64(stats.size_in_use),
            sqliteMem: sqliteCurrent,
            sqliteHighwater: sqliteHigh
        )
    }
}

@MainActor
private func measure(
    name: String,
    _ body: () async throws -> ([Double], String, Int)
) async throws -> ScenarioReport {
    await cleanupTransientCaches()
    let before = MemoryProbe.sample()
    let sampler = PeakSampler()
    PanelMemoryHold.shared.clear()
    PanelMemoryHold.shared.sampler = sampler
    sampler.start()
    let (latency, canonical, count) = try await body()
    let peak = sampler.stop(floor: before)
    if PanelMemoryHold.shared.sample == nil {
        malloc_zone_pressure_relief(malloc_default_zone(), 0)
    }
    let after = MemoryProbe.sample()
    let held = PanelMemoryHold.shared.sample
    let heldPeakPhys = PanelMemoryHold.shared.peakPhys
    let heldPeakRSS = PanelMemoryHold.shared.peakRSS
    PanelMemoryHold.shared.sampler = nil
    PanelMemoryHold.shared.clear()
    await cleanupTransientCaches()
    let physAfter = held?.phys ?? after.phys
    let rssAfter = held?.rss ?? after.rss
    let mallocAfter = held?.mallocInUse ?? after.mallocInUse
    let physPeak = held == nil ? max(peak.phys, after.phys) : max(heldPeakPhys, physAfter)
    let rssPeak = held == nil ? max(peak.rss, after.rss) : max(heldPeakRSS, rssAfter)
    return ScenarioReport(
        name: name,
        phys_before: before.phys,
        phys_peak: physPeak,
        phys_after: physAfter,
        rss_before: before.rss,
        rss_peak: rssPeak,
        rss_after: rssAfter,
        malloc_in_use: mallocAfter,
        sqlite_mem: after.sqliteMem,
        sqlite_highwater: after.sqliteHighwater,
        latency_ms: latency,
        canonical_sha256: SHA256Hex(canonical),
        result_count: count
    )
}

@MainActor
private func cleanupTransientCaches() async {
    let store = DeckDataStore.shared
    if store.isPanelActive {
        store.setPanelActive(false)
    }
    SearchService.shared.clearPreparedTextCache()
    SemanticSearchService.shared.clearCache()
    DeckSQLManager.shared.clearSearchCache()
    await SmartContentCache.shared.clearAll()
    await DeckSQLManager.shared.shrinkMemory()
}

// MARK: - Canonical + sqlite

private func canonicalText(_ items: [ClipboardItem]) -> String {
    items.map { item in
        [
            String(item.id ?? -1),
            item.uniqueId,
            String(item.timestamp),
            item.itemType.rawValue,
            item.appName,
            item.customTitle ?? "",
            String(item.contentLength),
            SHA256Hex(item.searchText)
        ].joined(separator: "\t")
    }.joined(separator: "\n")
}

private func SHA256Hex(_ text: String) -> String {
    let digest = SHA256.hash(data: Data(text.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
}

private func elapsedMillis(since start: UInt64) -> Double {
    millis(from: start, to: DispatchTime.now().uptimeNanoseconds)
}

private func millis(from start: UInt64, to finish: UInt64) -> Double {
    Double(finish - start) / 1_000_000
}

@MainActor
private func wait(_ timeout: TimeInterval, _ predicate: @MainActor () -> Bool) async -> Bool {
    let start = Date()
    while Date().timeIntervalSince(start) < timeout {
        if predicate() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return predicate()
}

private func waitForEmbeddings(dbPath: String, timeout: TimeInterval) async -> Bool {
    let start = Date()
    var stable = 0
    var previousMissing = Int64.min
    while Date().timeIntervalSince(start) < timeout {
        let counts = dbCounts(dbPath)
        let missing = counts.items - counts.embedded
        if counts.items > 0, missing <= 0 {
            stable += 1
            if stable >= 2 { return true }
        } else if missing == previousMissing {
            stable += 1
        } else {
            stable = 0
        }
        previousMissing = missing
        print("MEMOPT_PROGRESS embeddings missing=\(missing) items=\(counts.items)")
        try? await Task.sleep(nanoseconds: 400_000_000)
    }
    let counts = dbCounts(dbPath)
    return counts.items > 0 && counts.embedded >= counts.items
}

private struct DBCounts {
    var items: Int64
    var embedded: Int64
}

private func dbCounts(_ path: String) -> DBCounts {
    guard let db = RawSQLite(path: path) else {
        return DBCounts(items: 0, embedded: 0)
    }
    let items = db.int64("SELECT COUNT(*) FROM ClipboardHistory") ?? 0
    let embedded = db.int64("SELECT COUNT(*) FROM ClipboardHistory_embedding") ?? 0
    return DBCounts(items: items, embedded: embedded)
}

private func hashColumns(_ stmt: OpaquePointer?, count: Int32, into hasher: inout SHA256) {
    for column in 0..<count {
        let type = sqlite3_column_type(stmt, column)
        switch type {
        case SQLITE_INTEGER:
            var value = sqlite3_column_int64(stmt, column).littleEndian
            withUnsafeBytes(of: &value) { hasher.update(bufferPointer: $0) }
        case SQLITE_FLOAT:
            var value = sqlite3_column_double(stmt, column).bitPattern.littleEndian
            withUnsafeBytes(of: &value) { hasher.update(bufferPointer: $0) }
        case SQLITE_TEXT, SQLITE_BLOB:
            if let blob = sqlite3_column_blob(stmt, column) {
                let size = Int(sqlite3_column_bytes(stmt, column))
                if size > 0 {
                    hasher.update(data: Data(bytes: blob, count: size))
                }
            }
        default:
            break
        }
        hasher.update(data: Data([UInt8(type)]))
    }
}

private func persistenceDigest(dbPath: String) throws -> String {
    guard let db = RawSQLite(path: dbPath) else {
        throw BenchError("unable to open \(dbPath) for persistence digest")
    }
    var hasher = SHA256()
    try db.stream(
        """
        SELECT id, unique_id, item_type, type, app_name, IFNULL(custom_title, ''),
               search_text, content_length, data, IFNULL(preview_data, X'')
        FROM ClipboardHistory ORDER BY id
        """
    ) { stmt in
        hasher.update(data: Data("row\n".utf8))
        hashColumns(stmt, count: 10, into: &hasher)
    }
    try db.stream(
        """
        SELECT id, text_hash, embedding
        FROM ClipboardHistory_embedding ORDER BY id
        """
    ) { stmt in
        hasher.update(data: Data("emb\n".utf8))
        hashColumns(stmt, count: 3, into: &hasher)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

private final class RawSQLite: @unchecked Sendable {
    nonisolated(unsafe) private var db: OpaquePointer?

    init?(path: String) {
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK else {
            return nil
        }
        sqlite3_busy_timeout(db, 5_000)
    }

    deinit {
        sqlite3_close(db)
    }

    static func integrityDescription(path: String) throws -> String {
        guard let db = RawSQLite(path: path) else {
            throw BenchError("unable to open \(path) for integrity check")
        }
        return db.text("PRAGMA integrity_check") ?? "unavailable"
    }

    func text(_ sql: String) -> String? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        guard let cString = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: cString)
    }

    func int64(_ sql: String) -> Int64? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return sqlite3_column_int64(stmt, 0)
    }

    func stream(_ sql: String, _ row: (OpaquePointer?) -> Void) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw BenchError("prepare failed: \(sql)")
        }
        defer { sqlite3_finalize(stmt) }
        while true {
            let status = sqlite3_step(stmt)
            if status == SQLITE_ROW {
                row(stmt)
            } else if status == SQLITE_DONE {
                return
            } else {
                throw BenchError("step failed \(status)")
            }
        }
    }
}

private struct BenchError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

private extension JSONEncoder {
    static let pretty: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
}

// MARK: - Deferred list text

/// List rows keep only the head of long texts. Checks, on a real database, that every
/// caller still gets the exact full text and payload, that releasing restores the
/// head, and reports how many text bytes the list keeps resident.
@MainActor
private func checkDeferredSearchText(manager: DeckSQLManager) async throws {
    let boundary = String(repeating: "e\u{301}", count: ClipboardItem.listTextLength * 2)
    guard ClipboardItem.prepareDeferredText(.init(text: boundary, resolveURL: true)) == nil else {
        throw BenchError("a string at the grapheme boundary was deferred")
    }
    let url = "https://example.com/" + String(repeating: "x", count: ClipboardItem.listTextLength * 2)
    for text in [boundary + "\r\n", url] {
        guard let sample = ClipboardItem.prepareDeferredText(.init(text: text, resolveURL: true)),
              sample.head.utf8.elementsEqual(text.prefix(ClipboardItem.listTextLength).utf8),
              sample.tail.utf8.elementsEqual(text.suffix(ClipboardItem.listTextLength).utf8),
              sample.url == text.asCompleteURL() else {
            throw BenchError("deferred preparation changed the exact grapheme cuts or full URL")
        }
    }

    var originals: [String: String] = [:]
    let base = Int64(Date().timeIntervalSince1970 * 1000)
    for index in 0..<40 {
        let isLarge = index % 8 == 0
        let body = String(repeating: isLarge ? "大文本内容 lorem ipsum " : "short ", count: isLarge ? 60_000 : 3)
        let text = "row \(index) " + body + (isLarge ? "\nhttps://example.com/tail-\(index) end" : "")
        let item = ClipboardItem(
            pasteboardType: .string, data: Data(text.utf8), previewData: nil,
            timestamp: base + Int64(index), appPath: "", appName: "MemOpt",
            searchText: text, contentLength: text.utf8.count
        )
        guard await manager.insert(item: item, scheduleSemanticEmbedding: false) > 0 else {
            throw BenchError("insert failed at \(index)")
        }
        originals[item.uniqueId] = text
    }

    let rows = await manager.fetchListPage(limit: 50, cursor: nil)
    guard let items = await manager.preparePresentationItems(rows) else { throw BenchError("presentation was superseded") }
    guard items.count == originals.count else { throw BenchError("expected \(originals.count) rows, got \(items.count)") }

    var deferred = 0
    var residentBytes = 0
    var fullBytes = 0
    for item in items {
        guard let original = originals[item.uniqueId] else { throw BenchError("unknown row \(item.uniqueId)") }
        let isLarge = original.utf8.count > ClipboardItem.deferredSearchTextThreshold
        let head = item.listText
        residentBytes += head.utf8.count
        fullBytes += original.utf8.count
        if isLarge {
            deferred += 1
            guard head == String(original.prefix(ClipboardItem.listTextLength)) else { throw BenchError("head mismatch") }
            guard item.url == original.asCompleteURL() else { throw BenchError("url differs from full-text result") }
        } else {
            guard head == original else { throw BenchError("short text was altered") }
        }
        for length in [Const.maxSmartAnalysisLength, LaTeXPreviewRenderer.detectionSampleLimit] {
            guard item.analysisTextSource.sample(maxLength: length) == ClipboardItem.sampleText(original, maxLength: length) else {
                throw BenchError("analysis sample (\(length)) differs from the full-text sample")
            }
        }
        let expectedLanguage = SmartTextService.shared.detectCodeLanguage(
            in: ClipboardItem.sampleText(original, maxLength: 2_048)
        )
        guard item.contextAwareCodeLanguage == expectedLanguage, item.listText == head else {
            throw BenchError("context-aware language detection changed or loaded the deferred text")
        }
        guard item.searchText == original else { throw BenchError("full text mismatch") }
        item.clearTransientVisualCaches()
        guard item.listText == (isLarge ? String(original.prefix(ClipboardItem.listTextLength)) : original) else {
            throw BenchError("release did not restore the head")
        }
        guard item.searchText == original else { throw BenchError("reload after release mismatch") }
        // Once the payload shares storage with the text, the text stays loaded.
        guard item.loadFullData() == Data(original.utf8) else { throw BenchError("payload mismatch") }
        item.clearTransientVisualCaches()
        guard item.listText == original, item.data == Data(original.utf8) else {
            throw BenchError("payload-backed text was released")
        }
    }
    guard deferred == 5 else { throw BenchError("expected 5 deferred rows, got \(deferred)") }

    // When the full text cannot be read back, the item must refuse to be written.
    guard let largeItem = items.first(where: { (originals[$0.uniqueId]?.utf8.count ?? 0) > ClipboardItem.deferredSearchTextThreshold }),
          let largeId = largeItem.id,
          let original = originals[largeItem.uniqueId] else { throw BenchError("no large row") }
    let unreadable = ClipboardItem(
        pasteboardType: .string, data: Data(), previewData: nil,
        timestamp: largeItem.timestamp, appPath: "", appName: "MemOpt",
        searchText: original, contentLength: original.utf8.count, id: largeId, uniqueId: largeItem.uniqueId, dataIsFull: false
    )
    unreadable.deferLongSearchText { nil }
    guard !unreadable.isSearchTextComplete else { throw BenchError("failed load reported as complete") }
    await manager.update(id: largeId, item: unreadable)
    guard manager.fetchSearchText(for: largeId) == original else { throw BenchError("incomplete item overwrote stored text") }

    let store = DeckDataStore.shared
    store.notePanelWillPresent()
    store.prepareInitialData()
    await store.preparedTask?.value
    guard store.preparedSnapshot != nil else { throw BenchError("panel did not prepare a deferred first page") }
    manager.reinitialize()
    store.setPanelActive(true)
    guard store.preparedSnapshot == nil, !store.preparedCommittedDuringPresentation else {
        throw BenchError("panel published a page prepared before database reopen")
    }
    await store.preparedTask?.value
    guard store.preparedCommittedDuringPresentation,
          store.items.map(\.uniqueId) == Array(items.prefix(store.initialPresentationPageSize)).map(\.uniqueId) else {
        throw BenchError("panel did not publish the same first page after database reopen")
    }
    print("MEMOPT_DEFERRED rows=\(items.count) deferred=\(deferred) resident_text_bytes=\(residentBytes) full_text_bytes=\(fullBytes)")
}

@MainActor
private func checkEncryptedSearchCache() async throws {
    let db = try Connection(.inMemory)
    let key = SymmetricKey(size: .bits256)
    func seal(_ text: String) throws -> String {
        guard let data = try AES.GCM.seal(Data(text.utf8), using: key).combined else {
            throw BenchError("missing combined ciphertext")
        }
        return data.base64EncodedString()
    }

    try db.run("CREATE TABLE fixture (id INTEGER PRIMARY KEY, search_text TEXT, app_name TEXT, custom_title TEXT)")
    try db.run("INSERT INTO fixture VALUES (1, ?, 'legacy app', NULL)", "legacy Needle!")
    try db.run("INSERT INTO fixture VALUES (2, ?, '', ?)", seal("different text"), seal("Needle in title"))
    try db.run("INSERT INTO fixture VALUES (3, ?, ?, NULL)", seal("different text"), seal("Needle in app"))
    let rows = Array(try db.prepare(Table("fixture").order(Col.id.desc)))
    let cache = EncryptedSearchCache()
    let scope = cache.scope
    guard let revision = cache.revision(in: scope) else { throw BenchError("missing encrypted search revision") }
    let cold = await cache.matchingIDs(
        in: rows, keyword: "needle", limit: 3, scope: scope, revision: revision, firstRowIndex: 0
    ) { pthread_main_np() == 0 ? key : nil }
    let warm = await cache.matchingIDs(
        in: rows, keyword: "needle", limit: 2, scope: scope, revision: revision, firstRowIndex: 0
    ) { nil }
    guard cold == [3, 2, 1], warm == [3, 2] else {
        throw BenchError("encrypted search changed ordered results or ran its key lookup on the main thread")
    }

    cache.invalidate()
    guard let freshRevision = cache.revision(in: scope) else { throw BenchError("routine eviction revoked the search") }
    let evicted = await cache.matchingIDs(
        in: rows, keyword: "needle", limit: 3, scope: scope, revision: freshRevision, firstRowIndex: 0
    ) {
        cache.invalidate()
        return key
    }
    guard let postEviction = cache.revision(in: scope) else { throw BenchError("routine eviction revoked the search") }
    let unavailable = await cache.matchingIDs(
        in: rows, keyword: "needle", limit: 3, scope: scope, revision: postEviction, firstRowIndex: 0
    ) { nil }
    guard evicted == [3, 2, 1], unavailable == [1] else {
        throw BenchError("eviction altered matches or allowed an old batch to refill the cache")
    }
    let revoked = await cache.matchingIDs(
        in: rows, keyword: "needle", limit: 3, scope: scope, revision: postEviction, firstRowIndex: 0
    ) {
        cache.invalidate(revokingScope: true)
        return key
    }
    guard revoked == nil, cache.revision(in: scope) == nil else {
        throw BenchError("revoked search returned matches")
    }
    print("MEMOPT_ENCRYPTED_SEARCH_CACHE_OK")
}

// MARK: - Filter switch

/// Main-thread time spent turning the first list page into items for each panel
/// type filter, on the database in the isolated storage.
@MainActor
private func measureFilterSwitch(manager: DeckSQLManager) async {
    let filters: [(name: String, types: [String]?)] = [
        ("all", nil),
        ("text", ["text", "richText", "url", "color", "code"]),
        ("image", ["image"]),
        ("file", ["file"]),
    ]
    for (name, types) in filters {
        let filter: SQLite.Expression<Bool>? = types.map { $0.contains(Col.itemType) }
        var samples: [Double] = []
        var rowCount = 0
        var longCount = 0
        for _ in 0..<5 {
            let rows = await manager.fetchListPage(filter: filter, limit: Const.pageSize, cursor: nil)
            let start = DispatchTime.now().uptimeNanoseconds
            let items = await manager.mapRowsToClipboardItems(rows, loadFullData: false)
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            rowCount = items.count
            longCount = items.filter { $0.itemType != .image && $0.listText.utf8.count < $0.contentLength / 2 }.count
        }
        samples.sort()
        print("MEMOPT_FILTER \(name) rows=\(rowCount) deferred=\(longCount) "
            + "map_ms_median=\(String(format: "%.1f", samples[2])) map_ms_max=\(String(format: "%.1f", samples[4]))")
    }
}
#endif
