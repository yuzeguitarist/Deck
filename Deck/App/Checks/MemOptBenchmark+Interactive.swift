// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import Foundation
import SQLite3

extension MemOptBenchmark {
    struct InteractiveSample: Encodable {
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

    struct InteractivePhase: Encodable {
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

    struct InteractiveReport: Encodable {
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

    static func interactiveSearchMode() throws -> SearchMode {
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

    struct ColdOpenLoadReport: Encodable {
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
    static func openColdPanel(store: DeckDataStore) async throws -> UInt64 {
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
    static func runColdOpenLoad(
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
    static func runInteractive(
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
    static func runPublicationRace(manager: DeckSQLManager, dbPath: String, active: MemOptIsolation.Active) async throws {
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

    struct InteractiveEvent: Sendable {
        var event: DeckDataStore.BenchmarkSearchEvent
        var serial: UInt64
        var time: UInt64
    }

    @MainActor
    static func runSubmittedSearch(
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
    static func sampleInteractiveSearch(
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

    struct SearchProcessUsage {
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
}
#endif
