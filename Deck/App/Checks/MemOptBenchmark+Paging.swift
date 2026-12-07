// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import Foundation
@preconcurrency import SQLite

extension MemOptBenchmark {
    @MainActor
    static func checkPaging(manager: DeckSQLManager, dbPath: String) async throws {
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
    static func checkTagSwitching(store: DeckDataStore, tagId: Int, allIDs: [String], taggedIDs: [String]) async throws {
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
    static func checkHybridPaging(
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
}
#endif
