// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import Foundation

extension MemOptBenchmark {
    @MainActor
    static func runSuite(manager: DeckSQLManager, dbPath: String, active: MemOptIsolation.Active) async throws {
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
    static func measureLoad(store: DeckDataStore) async throws -> ScenarioReport {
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
    static func measureSearch(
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

    nonisolated static func searchForExtreme(mode: SearchMode, keyword: String) async {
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
    static func measureExtreme(store: DeckDataStore, expectedFuzzy: String) async throws -> ScenarioReport {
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
    static func measureMaintain(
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
    static func runUISearch(store: DeckDataStore, keyword: String, mode: SearchMode) async throws -> (String, Int) {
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

    struct ScenarioReport: Codable {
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

    struct RunReport: Codable {
        var run: String
        var db_path: String
        var item_count: Int
        var embedding_count: Int
        var persistence_sha256: String
        var scenarios: [ScenarioReport]
    }
}
#endif
