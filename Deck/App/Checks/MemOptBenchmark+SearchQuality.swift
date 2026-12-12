// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import CryptoKit
import Foundation
import NaturalLanguage
@preconcurrency import SQLite

extension MemOptBenchmark {
    @MainActor
    static func checkSearchQuality(manager: DeckSQLManager, dbPath: String) async throws {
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
        try await checkFacetedSearch(manager: manager, dbPath: dbPath)
    }

    @MainActor
    static func checkAmbiguousSearchTerms(manager: DeckSQLManager) async throws {
        let tagged = await manager.searchFacetedLiteralIds(
            query: SearchQuery("jpeg", tags: [.init(id: 77, name: "jpeg")]), tagId: 77, limit: 1
        )
        let example = SearchSnapshot(uniqueId: "example", rowId: 1, timestamp: 0, title: "",
                                     text: "ISSUE today 39281", appName: "Notes")
        let regex = SearchService.shared.searchUniqueIds(query: "^ISSUE today [0-9]+$", within: [example], mode: .mixed)
        let scattered = SearchSnapshot(uniqueId: "scattered", rowId: 2, timestamp: 0, title: "",
                                       text: "system display settings", appName: "Notes")
        let words = SearchService.shared.searchUniqueIds(query: "system settings", within: [scattered], mode: .exact)
        guard tagged.count == 1, regex == ["example"], words == ["scattered"] else {
            throw BenchError("format tag, mixed regex, scattered alias words: \(tagged) / \(regex) / \(words)")
        }
        guard SearchService.shared.searchUniqueIds(query: "\"system settings\"", within: [scattered], mode: .exact).isEmpty else {
            throw BenchError("a quoted app name matched nonadjacent words")
        }
    }

    @MainActor
    static func checkTypedSearchRules(store: DeckDataStore) async throws {
        let inline = SearchRuleParser.parseUserQuery("dense app:Finder phrase")
        let path = SearchRuleParser.parseUserQuery("/app: /tmp/report/")
        let combined = SearchRuleParser.parseUserQuery("/app:Finder /foo/")
        guard inline.keyword == "dense phrase", !inline.ruleFilters.isEmpty,
              path.keyword == "/app: /tmp/report/", path.ruleFilters.isEmpty,
              combined.keyword == "/foo/", !combined.ruleFilters.isEmpty else {
            throw BenchError("inline app filter or explicit path regex was changed")
        }
        for raw in ["/type:bogus", "/app:+", "/date:"] {
            let parsed = SearchRuleParser.parseUserQuery(raw)
            guard parsed.keyword == raw, parsed.ruleFilters.isEmpty else {
                throw BenchError("invalid typed rule consumed the keyword \(raw)")
            }
        }
        let incomplete = "\(SearchRuleToken.marker)type:"
        guard await store.searchItems(keyword: incomplete, limit: 3).isEmpty,
              await store.fetchRecent(count: 3).count == 3 else {
            throw BenchError("a malformed Shortcuts query fell back to recent history")
        }
        let cpp = SearchRuleParser.parseUserQuery("lang:c++|swift vector")
        guard cpp.keyword == "vector", cpp.ruleFilters.includeLanguages == [.cpp, .swift] else {
            throw BenchError("language rule split C++ at the list separator")
        }
    }

    struct SearchRelevanceCorpus: Decodable {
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

    struct SearchRelevanceReport: Encodable {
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
    static func measureSearchRelevance(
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
    static func relevanceSearch(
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

    @MainActor
    static func withEncryptedSearchFixtures(
        _ manager: DeckSQLManager, check: () async throws -> Void
    ) async throws {
        if MemOptIsolation.isProtected { return try await check() }
        guard SecurityService.shared.getOrCreateEncryptionKey() != nil else {
            throw BenchError("failed to initialize isolated encryption key")
        }
        MemOptIsolation.isProtected = true
        defer { MemOptIsolation.isProtected = false }
        do {
            guard await manager.migrateEncryption(encrypt: true) else {
                throw BenchError("failed to encrypt isolated search fixtures")
            }
            try await check()
        } catch {
            guard await manager.migrateEncryption(encrypt: false) else {
                throw BenchError("failed to decrypt isolated search fixtures after: \(error)")
            }
            throw error
        }
        guard await manager.migrateEncryption(encrypt: false) else {
            throw BenchError("failed to restore isolated search fixtures")
        }
    }

    @MainActor
    static func verifyEncryptedScope(_ manager: DeckSQLManager) async throws {
        // More than one page of newer rows from unrelated apps precedes this one.
        let filter = SearchRuleFilters(appNames: ["CafeApp"])
        let (_, candidates) = await manager.semanticWindow(
            filter: nil, limit: 1, securityMode: true, appFilter: filter.appFilter, isCurrent: { true }
        )
        let clips = await DeckDataStore.shared.fetchByApp(appName: "CafeApp", limit: 1)
        guard clips.first?.uniqueId == "f-app-name", candidates.count == 1,
              candidates.first?.id == clips.first?.id else {
            throw BenchError("encrypted source app did not scope the semantic window or Shortcuts search")
        }
    }

    @MainActor
    static func checkEncryptedSearchCache() async throws {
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

        // Verify faceted multi-term matching over AES-GCM encrypted search_text / app_name / custom_title.
        try db.run("""
            CREATE TABLE faceted_fixture (
                id INTEGER PRIMARY KEY,
                timestamp INTEGER,
                search_text TEXT,
                app_name TEXT,
                app_path TEXT,
                custom_title TEXT,
                item_type TEXT,
                type TEXT,
                tag_id INTEGER,
                received_from_lan INTEGER
            )
            """)
        try db.run(
            "INSERT INTO faceted_fixture VALUES (10, 100, ?, ?, '/System/Library/CoreServices/Finder.app', NULL, 'image', 'public.file-url', -1, 0)",
            seal("/Users/example/Downloads/a1234.png\na1234.png"), seal("Finder")
        )
        try db.run(
            "INSERT INTO faceted_fixture VALUES (11, 200, ?, ?, '/System/Library/CoreServices/Finder.app', NULL, 'image', 'public.file-url', -1, 0)",
            seal("/Users/example/Downloads/b9999.png\nb9999.png"), seal("Finder")
        )
        try db.run(
            "INSERT INTO faceted_fixture VALUES (12, 150, ?, ?, '/System/Library/CoreServices/Finder.app', NULL, 'image', 'public.file-url', -1, 0)",
            seal("/Users/me/Desktop/a8888.png\na8888.png"), seal("访达")
        )
        try db.run(
            "INSERT INTO faceted_fixture VALUES (13, 300, ?, ?, '/Applications/Safari.app', NULL, 'image', 'public.file-url', -1, 0)",
            seal("/Users/me/Desktop/a1234.png\na1234.png"), seal("Safari")
        )
        try db.run(
            "INSERT INTO faceted_fixture VALUES (14, 310, ?, ?, '/System/Applications/Preview.app', NULL, 'image', 'public.png', -1, 0)",
            seal(""), seal("Preview")
        )
        let facetedRows = Array(try db.prepare(Table("faceted_fixture").order(Col.ts.desc, Col.id.desc)))
        let facetedCache = EncryptedSearchCache()
        let fScope = facetedCache.scope
        guard let fRev = facetedCache.revision(in: fScope) else { throw BenchError("missing faceted cache revision") }
        let preparedFinder = SearchQueryMatcher.PreparedQuery(SearchQuery("image finder a png"))
        guard let coldFaceted = await facetedCache.matchingFaceted(
            in: facetedRows, prepared: preparedFinder, limit: 10, scope: fScope, revision: fRev, firstRowIndex: 0,
            loadKey: { pthread_main_np() == 0 ? key : nil }
        ),
        let warmFaceted = await facetedCache.matchingFaceted(
            in: facetedRows, prepared: preparedFinder, limit: 10, scope: fScope, revision: fRev, firstRowIndex: 0,
            loadKey: { nil }
        ) else {
            throw BenchError("encrypted faceted search failed on cold or warm cache pass")
        }
        let sortedCold = coldFaceted.sorted(by: DeckSQLManager.FacetedMatch.ranksBefore)
        let sortedWarm = warmFaceted.sorted(by: DeckSQLManager.FacetedMatch.ranksBefore)
        guard sortedCold.map(\.id) == [12, 10], sortedWarm.map(\.id) == [12, 10] else {
            throw BenchError("encrypted faceted ranking expected [12, 10] (rejecting parent-path-only 11), got \(sortedCold.map(\.id)) / \(sortedWarm.map(\.id))")
        }

        let preparedPreview = SearchQueryMatcher.PreparedQuery(SearchQuery("png preview"))
        guard let previewMatches = await facetedCache.matchingFaceted(
            in: facetedRows, prepared: preparedPreview, limit: 10, scope: fScope, revision: fRev, firstRowIndex: 0,
            loadKey: { nil }
        ), previewMatches.map(\.id) == [14] else {
            throw BenchError("encrypted faceted search missed raw PNG screenshot")
        }

        // Single-term encrypted matchingIDs & faceted search must support bidirectional aliases
        // ("访达" -> "Finder", "微信"/"wx" -> "WeChat", "vscode" -> "Code"), unspaced CJK compounds,
        // localized `.app` bundles, and diacritics.
        try db.run(
            "INSERT INTO faceted_fixture VALUES (15, 320, ?, ?, '/Applications/Google Chrome.app/', ?, 'url', 'public.utf8-plain-text', -1, 0)",
            seal("https://example.com"), seal("Google Chrome"), seal("Café Menu")
        )
        try db.run(
            "INSERT INTO faceted_fixture VALUES (16, 330, ?, ?, '/Applications/WeChat.app', NULL, 'text', 'public.utf8-plain-text', -1, 0)",
            seal("差旅电子发票"), seal("WeChat")
        )
        try db.run(
            "INSERT INTO faceted_fixture VALUES (17, 340, ?, ?, '/Applications/Visual Studio Code.app', NULL, 'code', 'public.utf8-plain-text', -1, 0)",
            seal("struct EncryptedCheck {}"), seal("Code")
        )
        let extendedFacetedRows = Array(try db.prepare(Table("faceted_fixture").order(Col.ts.desc, Col.id.desc)))
        guard let encFinderIDs = await facetedCache.matchingIDs(
            in: extendedFacetedRows, keyword: "finder", limit: 10, scope: fScope, revision: fRev, firstRowIndex: 0,
            loadKey: { pthread_main_np() == 0 ? key : nil }
        ), encFinderIDs.contains(12), encFinderIDs.contains(10) else {
            throw BenchError("encrypted matchingIDs('finder') missed localized '访达'")
        }
        guard let encZhFinderIDs = await facetedCache.matchingIDs(
            in: extendedFacetedRows, keyword: "访达", limit: 10, scope: fScope, revision: fRev, firstRowIndex: 0,
            loadKey: { nil }
        ), encZhFinderIDs.contains(10), encZhFinderIDs.contains(12) else {
            throw BenchError("encrypted matchingIDs('访达') missed English Finder")
        }
        guard let encVscodeIDs = await facetedCache.matchingIDs(
            in: extendedFacetedRows, keyword: "vscode", limit: 10, scope: fScope, revision: fRev, firstRowIndex: 0,
            loadKey: { nil }
        ), encVscodeIDs == [17] else {
            throw BenchError("encrypted matchingIDs('vscode') failed")
        }
        guard let encWechatCompound = await facetedCache.matchingFaceted(
            in: extendedFacetedRows,
            prepared: SearchQueryMatcher.PreparedQuery(SearchQuery("微信发票")),
            limit: 10, scope: fScope, revision: fRev, firstRowIndex: 0,
            loadKey: { nil }
        ), encWechatCompound.map(\.id) == [16] else {
            throw BenchError("encrypted faceted unspaced '微信发票' failed")
        }
        guard let encChromeIDs = await facetedCache.matchingIDs(
            in: extendedFacetedRows, keyword: "googlechrome", limit: 10, scope: fScope, revision: fRev, firstRowIndex: 0,
            loadKey: { nil }
        ), encChromeIDs == [15] else {
            throw BenchError("encrypted matchingIDs('googlechrome') failed")
        }
        guard let encCafeIDs = await facetedCache.matchingIDs(
            in: extendedFacetedRows, keyword: "cafe", limit: 10, scope: fScope, revision: fRev, firstRowIndex: 0,
            loadKey: { nil }
        ), encCafeIDs == [15] else {
            throw BenchError("encrypted matchingIDs('cafe') missed diacritic 'Café Menu'")
        }

        print("MEMOPT_ENCRYPTED_SEARCH_CACHE_OK")
    }
}
#endif
