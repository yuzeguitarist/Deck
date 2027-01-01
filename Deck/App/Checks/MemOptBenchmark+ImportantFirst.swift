// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import os.lock
@preconcurrency import SQLite

/// The list of the panel against the history in the database, which says by itself what has to be shown.
extension MemOptBenchmark {
    private struct StoredClip: Equatable {
        let id: Int64
        let isImportant: Bool
        let timestamp: Int64
    }

    @MainActor
    private final class ImportantFirst {
        let store = DeckDataStore.shared
        let manager: DeckSQLManager
        var problems: [String] = []
        private var clock = Int64(1_700_000_000)
        private var texts = 0

        init(_ manager: DeckSQLManager) { self.manager = manager }

        func expect(_ condition: Bool, _ problem: @autoclosure () -> String) {
            if !condition { problems.append(problem()) }
        }

        /// The history as it happened, straight from the table.
        func history() async throws -> [StoredClip] {
            try await manager.syncWork { db in
                try db.prepare("SELECT id, tag_id, timestamp FROM ClipboardHistory").map { row in
                    StoredClip(id: row[0] as? Int64 ?? 0, isImportant: row[1] as? Int64 == -2, timestamp: row[2] as? Int64 ?? 0)
                }
            }.sorted { ($0.timestamp, $0.id) > ($1.timestamp, $1.id) }
        }

        func wholeList() async throws -> [Int64] {
            let history = try await history()
            return (history.filter(\.isImportant) + history.filter { !$0.isImportant }).map(\.id)
        }

        /// What is loaded is one stretch of the whole list, and the store knows whether there is more at either end.
        func checkWindow(_ step: String) async throws {
            let whole = try await wholeList(), shown = store.items.compactMap(\.id)
            guard let first = shown.first, let start = whole.firstIndex(of: first) else {
                return expect(whole.isEmpty && shown.isEmpty, "\(step): \(shown.count) of \(whole.count) clips, and the first is not in the history")
            }
            let stretch = Array(whole[start..<min(start + shown.count, whole.count)])
            expect(shown == stretch, "\(step): the list does not follow the order from place \(start): \(Self.difference(shown, stretch))")
            expect(store.hasNewerDataBeforeCurrentWindow == (start > 0), "\(step): \(start) clips before the list, and it says \(store.hasNewerDataBeforeCurrentWindow)")
            expect(store.hasMoreData == (start + shown.count < whole.count),
                   "\(step): \(whole.count - start - shown.count) clips after the list, and it says \(store.hasMoreData)")
        }

        private static func difference(_ shown: [Int64], _ wanted: [Int64]) -> String {
            guard let index = zip(shown, wanted).enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset else {
                return "\(shown.count) instead of \(wanted.count) clips"
            }
            return "at \(index) is \(shown[index]) instead of \(wanted[index])"
        }

        func insert(_ text: String? = nil, important: Bool = false, age: Int64? = nil) async throws -> Int64 {
            texts += 1
            clock += 1
            let id = await manager.insert(item: clip(text ?? "clip \(texts)", important: important, at: age.map { clock - $0 } ?? clock), scheduleSemanticEmbedding: false)
            guard id > 0 else { throw BenchError("could not store a clip") }
            return id
        }

        private func clip(_ text: String, important: Bool = false, at timestamp: Int64) -> ClipboardItem {
            ClipboardItem(
                pasteboardType: .string, data: Data(text.utf8), previewData: nil, timestamp: timestamp, appPath: "", appName: "App",
                searchText: text, contentLength: text.utf16.count, tagId: important ? DeckTag.importantTagId : -1
            )
        }

        /// A copy made while the panel is open.
        func copy(_ text: String? = nil) async -> Int64 {
            texts += 1
            clock += 1
            let item = clip(text ?? "copy \(texts)", at: clock)
            return await withCheckedContinuation { saved in
                store.insertItem(item, completion: { saved.resume(returning: $0.id ?? 0) }, shouldScheduleSemanticEmbedding: false)
            }
        }

        func open() async {
            store.notePanelWillPresent()
            store.primePresentationCacheIfNeeded()
            store.prepareInitialData()
            await store.preparedTask?.value
            store.setPanelActive(true)
            _ = await MemOptBenchmark.wait(5) { !self.store.isPreparingInitialPresentation && self.store.preparedSnapshot == nil }
        }

        func close() { store.setPanelActive(false) }

        func older() async {
            store.loadNextPage()
            await store.paginationTask?.value
        }

        func newer() async { _ = await store.loadNewerPageBeforeCurrentWindow() }

        func clear() async throws {
            close()
            _ = store.clearHistoryAndReset()
            guard await manager.count() == 0 else { throw BenchError("the history is not empty") }
        }
    }

    @MainActor
    static func checkImportantFirst(manager: DeckSQLManager) async throws {
        guard MemOptIsolation.isActive, await manager.count() == 0 else { throw BenchError("this check needs an empty isolated history") }
        if ProcessInfo.processInfo.environment["DECK_MEMOPT_RUN"] == "measure" { return try await measureOpening(manager) }
        let check = ImportantFirst(manager)
        for encrypted in [false, true] {
            MemOptIsolation.isProtected = encrypted
            let kind = encrypted ? "encrypted " : ""
            try await opening(check, kind)
            try await border(check, kind)
            try await changes(check, kind)
            try await outside(check, kind)
            try await interleaving(check, kind)
            try await pinned(check, kind)
            try await pasting(check, kind)
            try await kept(check, kind)
            try await sequences(check, kind, seed: encrypted ? 2 : 1)
        }
        MemOptIsolation.isProtected = false
        for problem in check.problems { print("IMPORTANT_FIRST_PROBLEM \(problem)") }
        guard check.problems.isEmpty else { throw BenchError("\(check.problems.count) problems") }
        print("MEMOPT_IMPORTANT_FIRST_OK")
    }

    /// What the first page of a large history costs, beside a page of the history by time alone.
    @MainActor
    private static func measureOpening(_ manager: DeckSQLManager) async throws {
        let count = 50_000
        for important in [0, 5, 300, 5_000, count] {
            try await manager.syncWork { db in
                try db.execute("""
                    DELETE FROM ClipboardHistory;
                    WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i < \(count - 1))
                    INSERT INTO ClipboardHistory (unique_id,type,item_type,data,timestamp,app_path,app_name,search_text,content_length,tag_id)
                    SELECT 'row' || i,'public.utf8-plain-text','text',CAST('clip ' || i AS BLOB),1700000000+i,'','App','clip ' || i,9,
                           CASE WHEN \(important) > 0 AND i % MAX(1, \(important == 0 ? 1 : count / important)) = 0 THEN -2 ELSE -1 END FROM n
                    """)
            }
            func median(_ read: () async -> Int) async -> (Double, Int) {
                var times: [Double] = [], rows = 0
                for _ in 0..<60 {
                    let start = DispatchTime.now().uptimeNanoseconds
                    rows = await read()
                    times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                }
                return (times.sorted()[30], rows)
            }
            let byTime = await median { await manager.fetchListPage(limit: 24).count }
            let opening = await median { await manager.fetchOpeningWindow(in: .importantFirst, limit: 24).rows.count }
            let prepared = await median { await manager.preparePresentationItems(await manager.fetchOpeningWindow(in: .importantFirst, limit: 24).rows)?.count ?? 0 }
            let history = HistoryPlace(timestamp: 1_700_000_000 + Int64(count / 2), id: .max)
            let next = await median { await manager.fetchListPage(in: .importantFirst, limit: 51, cursor: history).count }
            let nextByTime = await median { await manager.fetchListPage(limit: 51, cursor: history).count }
            print(String(format: "IMPORTANT_FIRST_COST %d of %d important: first page by time %.2f ms (%d clips), opening %.2f ms (%d clips), with its items %.2f ms, next page %.2f ms, by time %.2f ms",
                         important, count, byTime.0, byTime.1, opening.0, opening.1, prepared.0, next.0, nextByTime.0))
        }
        for condition in ["tag_id = -2 AND (timestamp, id) > (1, 1) ORDER BY timestamp ASC, id ASC", "tag_id != -2 AND (timestamp, id) < (9, 9) ORDER BY timestamp DESC, id DESC", "(timestamp, id) < (9, 9) ORDER BY timestamp DESC, id DESC"] {
            let plan = try await manager.syncWork { db in
                try db.prepare("EXPLAIN QUERY PLAN SELECT id, search_text FROM ClipboardHistory WHERE \(condition) LIMIT 24").map { "\($0[3] ?? "")" }
            }
            print("IMPORTANT_FIRST_PLAN \(condition): \(plan.joined(separator: "; "))")
        }
    }

    @MainActor
    private static func opening(_ check: ImportantFirst, _ kind: String) async throws {
        let store = check.store
        for (important, others) in [(0, 0), (3, 0), (0, 3), (3, 60), (200, 60), (200, 0)] {
            for newestIsImportant in important > 0 && others > 0 ? [false, true] : [important > 0] {
                try await check.clear()
                for index in 0..<max(important, others) {
                    if index < others { _ = try await check.insert() }
                    if index < important { _ = try await check.insert(important: true) }
                }
                if others > 0, important > 0 { _ = try await check.insert(important: newestIsImportant) }
                let step = "\(kind)opening with \(important) important and \(others) other clips, the newest \(newestIsImportant ? "important" : "not")"
                await check.open()
                try await check.checkWindow(step)
                let newest = try await check.history().first?.id
                let shown = store.items.compactMap(\.id)
                check.expect(newest.map(shown.contains) ?? shown.isEmpty, "\(step): the newest clip is not loaded")
                if let newest, let place = shown.firstIndex(of: newest), !newestIsImportant {
                    check.expect(place == min(important, place) && (place == important || place >= store.initialPresentationPageSize),
                                 "\(step): only \(place) important clips are loaded before the newest clip")
                }
                check.close()
                // The panel opens again with what it kept, before it has read anything.
                store.notePanelWillPresent()
                store.primePresentationCacheIfNeeded()
                check.expect(store.items.isEmpty || store.items.contains { $0.id == newest }, "\(step): the list kept for the next opening has no newest clip")
                if !store.items.isEmpty { try await check.checkWindow(step + ", again") }
                store.setPanelActive(true)
                check.close()
            }
        }
    }

    /// Reading on across the border, from both sides, with many clips at the same second.
    @MainActor
    private static func border(_ check: ImportantFirst, _ kind: String) async throws {
        let store = check.store
        try await check.clear()
        for index in 0..<260 { _ = try await check.insert(important: index % 2 == 0, age: Int64(index % 7)) }
        await check.open()
        for round in 0..<12 where store.hasMoreData {
            await check.older()
            try await check.checkWindow("\(kind)older page \(round)")
        }
        for round in 0..<12 where store.hasNewerDataBeforeCurrentWindow {
            await check.newer()
            try await check.checkWindow("\(kind)page before the list \(round)")
        }
        check.expect(store.items.compactMap(\.id) == (try await check.wholeList()), "\(kind)all pages together are not the whole list")
        guard await store.jumpToTrueListTail() else { throw BenchError("no jump to the oldest clip") }
        try await check.checkWindow("\(kind)after the jump to the oldest clip")
        for _ in 0..<12 where store.hasNewerDataBeforeCurrentWindow { await check.newer() }
        check.expect(store.items.compactMap(\.id) == (try await check.wholeList()), "\(kind)the pages from the oldest clip on are not the whole list")
        guard await store.jumpToTrueListHead() else { throw BenchError("no jump to the newest clip") }
        try await check.checkWindow("\(kind)after the jump to the newest clip")
        let newest = try await check.history().first?.id
        check.expect(store.items.contains { $0.id == newest }, "\(kind)the jump to the newest clip does not load it")
        check.close()
    }

    @MainActor
    private static func changes(_ check: ImportantFirst, _ kind: String) async throws {
        let store = check.store
        try await check.clear()
        var ids: [Int64] = []
        for index in 0..<90 { ids.append(try await check.insert("text \(index)", important: index % 30 == 5)) }
        await check.open()

        let copied = await check.copy()
        try await check.checkWindow("\(kind)a new copy")
        check.expect(store.items.firstIndex { $0.id == copied } == 3, "\(kind)a new copy is not at the start of the history")
        _ = await check.copy("text 35")
        try await check.checkWindow("\(kind)an important clip copied again")
        check.expect(store.items.first?.id == ids[35], "\(kind)an important clip copied again does not lead the important ones")

        for (step, clip, tag) in [
            ("marking", ids[80], DeckTag.importantTagId), ("marking a clip that is not loaded", ids[10], DeckTag.importantTagId),
            ("unmarking", ids[80], -1), ("unmarking a clip whose place is not loaded", ids[5], -1), ("another tag for an important clip", ids[10], 7),
        ] {
            await store.updateItemTagById(id: clip, tagId: tag)
            try await check.checkWindow(kind + step)
        }
        store.keepsListPosition = true
        await store.updateItemTagById(id: ids[78], tagId: DeckTag.importantTagId)
        try await check.checkWindow("\(kind)marking while the list keeps its position")
        store.keepsListPosition = false

        for index in [0, 1, 4] {
            let doomed = store.items[index]
            let before = store.items.compactMap(\.id)
            store.deleteFromPanel([doomed], confirmPermanent: { true }, beforeRemoval: {})
            await store.panelEdits.tail?.value
            try await check.checkWindow("\(kind)deleting place \(index)")
            store.undoPanelDeletion { _ in }
            await store.panelEdits.tail?.value
            check.expect(store.items.compactMap(\.id) == before, "\(kind)⌘Z does not bring place \(index) back")
        }

        // The edit turns a clip into an important one that is there already, which takes the newer time.
        let edited = store.items.first { $0.tagId == -1 }, twin = store.items.first { $0.tagId == DeckTag.importantTagId }
        if let edited, let twin {
            check.expect(await store.replaceText(of: edited, with: twin.searchText) != nil, "\(kind)the edit is not saved")
            try await check.checkWindow("\(kind)an edit that joins an important clip")
        }
        check.close()

        // What happens while the panel is closed shows as soon as it opens.
        let quiet = await check.copy()
        await store.updateItemTagById(id: ids[70], tagId: DeckTag.importantTagId)
        store.notePanelWillPresent()
        store.primePresentationCacheIfNeeded()
        check.expect(store.items.contains { $0.id == quiet } && store.items.contains { $0.id == ids[70] }, "\(kind)the list for the next opening misses changes")
        check.close()
    }

    /// Everything that reads the history elsewhere, and the lists that are not the whole history.
    @MainActor
    private static func outside(_ check: ImportantFirst, _ kind: String) async throws {
        let store = check.store
        try await check.clear()
        for index in 0..<70 { _ = try await check.insert("note \(index)", important: index % 9 == 4) }
        let history = try await check.history()
        let ids = history.map(\.id)
        await check.open()
        for isOpen in [true, false] {
            if !isOpen { check.close() }
            let place = isOpen ? "beside the open panel" : "with the panel closed"
            check.expect(await store.fetchRecentItems(limit: 20, types: []).compactMap(\.id) == Array(ids.prefix(20)), "\(kind)recent items \(place) are not the newest clips")
            check.expect(await store.fetchRecentItems(limit: 5, types: [.text]).compactMap(\.id) == Array(ids.prefix(5)), "\(kind)recent texts \(place) are not the newest clips")
            check.expect(await store.fetchRecent(count: 30).compactMap(\.id) == Array(ids.prefix(30)), "\(kind)recent clips \(place) are not the newest ones")
            let page = await check.manager.fetchListPage(limit: 25, cursor: .init(timestamp: history[9].timestamp, id: history[9].id))
            check.expect(page.compactMap { try? $0.get(Col.id) } == Array(ids[10..<35]), "\(kind)a page of deckclip \(place) is not in order")
            let found = await store.searchItemsForAI(
                keyword: "", typeFilter: nil, tagId: -1, ruleFilters: .init(), preferredMode: .exact, useAutoMode: false, limit: 15)
            check.expect(found?.items.compactMap(\.id) == Array(ids.prefix(15)), "\(kind)the list for the AI \(place) is not in order")
        }
        await check.open()
        var rules = SearchRuleFilters()
        rules.appNames = ["App"]
        for (name, types, tag, rule) in [
            ("a kind", ["text"], -1, SearchRuleFilters()), ("the Important view", nil, DeckTag.importantTagId, SearchRuleFilters()), ("a rule", nil, -1, rules),
        ] as [(String, [String]?, Int, SearchRuleFilters)] {
            store.search(keyword: "", typeFilter: types, tagId: tag, ruleFilters: rule, searchMode: .exact)
            try await store.searchTask?.value
            while store.hasMoreData {
                let count = store.items.count
                await check.older()
                if store.items.count == count { break }
            }
            let wanted = history.filter { tag == -1 || $0.isImportant }.map(\.id)
            check.expect(store.items.compactMap(\.id) == wanted, "\(kind)\(name) has lost its order")
        }
        await store.loadInitialData()
        try await check.checkWindow("\(kind)back from a filter")
        check.close()
    }

    /// Changes that arrive when a page has been read and is not in the list yet.
    @MainActor
    private static func interleaving(_ check: ImportantFirst, _ kind: String) async throws {
        let store = check.store
        defer { store.benchmarkBeforeSearchPublication = nil }
        for towardsOlder in [true, false] {
            for change in ["marking", "unmarking", "deleting", "copying", "opening anew", "jumping to the oldest clip"] {
                try await check.clear()
                for index in 0..<220 { _ = try await check.insert(important: index % 2 == 0) }
                await check.open()
                await towardsOlder ? check.older() : check.newer()
                let whole = try await check.wholeList()
                guard let last = store.items.last?.id, let first = store.items.first?.id,
                      let end = whole.firstIndex(of: last), let start = whole.firstIndex(of: first), start > 2, end + 3 < whole.count else {
                    check.expect(false, "\(kind)the list opens without clips on both sides")
                    return check.close()
                }
                // A clip of the page that is on its way.
                let coming = whole[towardsOlder ? end + 2 : start - 2]
                let uniqueId = try await check.manager.fetch(id: coming)?.get(Col.uniqueId) ?? ""
                store.benchmarkBeforeSearchPublication = { _ in
                    store.benchmarkBeforeSearchPublication = nil
                    switch change {
                    case "marking": await store.updateItemTagById(id: towardsOlder ? coming : whole[whole.count - 1], tagId: DeckTag.importantTagId)
                    case "unmarking": await store.updateItemTagById(id: towardsOlder ? whole[0] : coming, tagId: -1)
                    case "deleting": _ = await store.deleteItemByUniqueId(uniqueId)
                    case "copying": _ = await check.copy()
                    case "opening anew": await store.loadInitialData()
                    // The jump ends the reading that waits here, so it must not run in it.
                    default: check.expect(await Task { await store.jumpToTrueListTail() }.value, "\(kind)the jump during a page does not happen")
                    }
                }
                await towardsOlder ? check.older() : check.newer()
                check.expect(store.benchmarkBeforeSearchPublication == nil, "\(kind)no page was read")
                try await check.checkWindow("\(kind)\(change) during a page, older \(towardsOlder)")
                check.close()
            }
        }

        // The database has a change already, and the list hears of it only after the next pages.
        await check.open()
        guard let moving = store.items.first?.id else { throw BenchError("no clip in front") }
        await check.manager.updateItemTags(ids: [moving], tagId: -1)
        for _ in 0..<8 where store.hasMoreData { await check.older() }
        let shown = store.items.compactMap(\.id)
        check.expect(shown.filter { $0 == moving }.count == 1, "\(kind)a clip is shown twice before the list hears of its new place")
        await store.updateItemTagById(id: moving, tagId: -1)
        try await check.checkWindow("\(kind)after the list heard of a new place")
        check.close()
    }

    /// A pinned panel: what is pasted from it stays where it is, and the pages go on from there on both sides.
    @MainActor
    private static func pinned(_ check: ImportantFirst, _ kind: String) async throws {
        let store = check.store
        try await check.clear()
        for index in 0..<400 { _ = try await check.insert(important: index % 2 == 0) }
        await check.open()
        await check.older()
        await check.newer()
        store.keepsListPosition = true
        let order = store.items.compactMap(\.id)
        for item in [store.items.first, store.items.last, store.items[order.count / 2]].compactMap({ $0 }) { store.recordPaste(item) }
        guard await wait(5, { UnfinishedWork.isEmpty }) else { throw BenchError("the pastes do not end") }
        check.expect(store.items.compactMap(\.id) == order, "\(kind)pasting from a pinned panel moves its clips")
        for _ in 0..<8 where store.hasMoreData { await check.older() }
        for _ in 0..<8 where store.hasNewerDataBeforeCurrentWindow { await check.newer() }
        let shown = store.items.compactMap(\.id), all = try await check.wholeList()
        check.expect(!store.hasMoreData && !store.hasNewerDataBeforeCurrentWindow, "\(kind)the pages of a pinned panel do not end")
        check.expect(shown.count == all.count && Set(shown) == Set(all), "\(kind)after pasting from a pinned panel, \(shown.count) cards show \(Set(shown).count) clips of \(all.count)")
        store.keepsListPosition = false
        await store.loadInitialData()
        try await check.checkWindow("\(kind)after the pinned panel")
        check.close()
    }

    /// What was used is the newest clip once the database has it, also when much else happens to it.
    @MainActor
    private static func pasting(_ check: ImportantFirst, _ kind: String) async throws {
        let store = check.store
        try await check.clear()
        for index in 0..<400 { _ = try await check.insert(important: index % 2 == 0) }
        await check.open()
        guard await store.jumpToTrueListTail() else { throw BenchError("no jump to the oldest clip") }
        for _ in 0..<2 { await check.newer() }

        // More clips than a page has keep their places here, and are the next ones in the database.
        store.keepsListPosition = true
        for item in store.items.prefix(Const.pageSize + 20) { store.recordPaste(item) }
        guard await wait(5, { UnfinishedWork.isEmpty }) else { throw BenchError("the pastes do not end") }
        for _ in 0..<12 where store.hasNewerDataBeforeCurrentWindow { await check.newer() }
        let shown = store.items.compactMap(\.id), all = try await check.wholeList()
        check.expect(!store.hasNewerDataBeforeCurrentWindow && shown.count == all.count && Set(shown) == Set(all),
                     "\(kind)after pasting more than a page from a pinned panel, \(shown.count) cards show \(Set(shown).count) clips of \(all.count), and there are more: \(store.hasNewerDataBeforeCurrentWindow)")
        store.keepsListPosition = false
        await store.loadInitialData()

        // Another device deletes a clip while it is pasted here.
        let gone = store.items[5]
        guard gone.isImportant, let id = gone.id else { throw BenchError("no clip that was not used yet") }
        try await check.manager.syncWork { _ = try $0.run("DELETE FROM ClipboardHistory WHERE id = ?", id) }
        store.recordPaste(gone)
        store.removeFromHistory([id])
        guard await wait(5, { UnfinishedWork.isEmpty }) else { throw BenchError("the paste does not end") }
        try await check.checkWindow("\(kind)a clip that was deleted elsewhere while it was pasted")
        check.expect(store.heldPlaces.isEmpty, "\(kind)the place of a deleted clip is kept")

        // The database refuses the new time.
        try await check.manager.syncWork { try $0.execute("CREATE TRIGGER refuse BEFORE UPDATE OF timestamp ON ClipboardHistory BEGIN SELECT RAISE(ABORT, 'refused'); END") }
        let refused = store.items[5]
        guard refused.isImportant else { throw BenchError("no clip that was not used yet") }
        store.recordPaste(refused)
        guard await wait(5, { UnfinishedWork.isEmpty }) else { throw BenchError("the paste does not end") }
        try await check.manager.syncWork { try $0.execute("DROP TRIGGER refuse") }
        try await check.checkWindow("\(kind)a paste that could not be stored")
        let stored = try await check.history().first { $0.id == refused.id }
        check.expect(store.items.first { $0.id == refused.id }?.timestamp == stored?.timestamp, "\(kind)a paste that could not be stored changes the time of the clip")

        // In a pinned panel, the same clip is pasted twice at once. Only the second time is stored.
        let refusals = OSAllocatedUnfairLock(initialState: 1)
        try await check.manager.syncWork { db in
            db.createFunction("refuses", argumentCount: 0) { _ in
                refusals.withLock { left in
                    defer { left = max(0, left - 1) }
                    return Int64(left)
                }
            }
            try db.execute("CREATE TRIGGER refuse BEFORE UPDATE OF timestamp ON ClipboardHistory WHEN refuses() = 1 BEGIN SELECT RAISE(ABORT, 'refused'); END")
        }
        store.keepsListPosition = true
        let twice = store.items[6], before = twice.timestamp, places = store.items.compactMap(\.id)
        guard twice.isImportant else { throw BenchError("no clip that was not used yet") }
        store.recordPaste(twice)
        store.recordPaste(twice)
        guard await wait(5, { UnfinishedWork.isEmpty }) else { throw BenchError("the pastes do not end") }
        try await check.manager.syncWork { try $0.execute("DROP TRIGGER refuse") }
        check.expect(refusals.withLock { $0 } == 0 && store.items.compactMap(\.id) == places, "\(kind)a paste that could not be stored moves a clip of a pinned panel")
        let time = try await check.history().first { $0.id == twice.id }?.timestamp ?? 0
        check.expect(time > before && store.items.first { $0.id == twice.id }?.timestamp == time, "\(kind)the clip does not have the time of its second paste")
        store.keepsListPosition = false
        await store.loadInitialData()
        try await check.checkWindow("\(kind)after pasting a clip twice")
        check.close()
    }

    /// What the closed panel keeps has the newest clip, or nothing at all, with many important clips in front.
    @MainActor
    private static func kept(_ check: ImportantFirst, _ kind: String) async throws {
        let store = check.store
        for change in ["copying an important clip again", "deleting the newest clip", "marking the newest clip", "pasting an important clip", "a new copy"] {
            try await check.clear()
            var ids: [Int64] = []
            for index in 0..<200 { ids.append(try await check.insert("text \(index)", important: index % 20 < 18 && index != 199)) }
            await check.open()
            check.close()
            guard store.openingWindow?.hasNewer == true else { throw BenchError("the closed panel keeps no window") }
            switch change {
            case "copying an important clip again": _ = await check.copy("text 197")
            case "deleting the newest clip": await store.deleteItemById(id: ids[199])
            case "marking the newest clip": await store.updateItemTagById(id: ids[199], tagId: DeckTag.importantTagId)
            case "pasting an important clip":
                guard let item = await store.fetchItems(ids: [ids[150]]).first else { throw BenchError("no clip to paste") }
                store.recordPaste(item)
                guard await wait(5, { UnfinishedWork.isEmpty }) else { throw BenchError("the paste does not end") }
            default: _ = await check.copy()
            }
            store.notePanelWillPresent()
            store.primePresentationCacheIfNeeded()
            let newest = try await check.history().first?.id
            check.expect(store.items.isEmpty || store.items.contains { $0.id == newest }, "\(kind)after \(change) the closed panel keeps a list without the newest clip")
            store.setPanelActive(true)
            check.close()
        }
    }

    /// Long random runs, after each step of which the list is compared with the history.
    @MainActor
    private static func sequences(_ check: ImportantFirst, _ kind: String, seed: UInt64) async throws {
        let store = check.store
        struct Dice: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }
        var dice = Dice(state: seed)
        for run in 0..<4 {
            try await check.clear()
            for _ in 0..<[0, 30, 140, 260][run] { _ = try await check.insert(important: Int.random(in: 0..<10, using: &dice) < [2, 2, 5, 9][run]) }
            await check.open()
            let problems = check.problems.count
            for step in 0..<60 where check.problems.count == problems {
                let whole = try await check.wholeList()
                var name = ""
                switch Int.random(in: 0..<12, using: &dice) {
                case 0, 1: name = "copy"; _ = await check.copy()
                case 2, 3, 4:
                    guard let id = whole.randomElement(using: &dice) else { continue }
                    let tag = Bool.random(using: &dice) ? DeckTag.importantTagId : -1
                    name = "tag \(tag)"
                    await store.updateItemTagById(id: id, tagId: tag)
                case 5, 6: name = "older"; await check.older()
                case 7, 8: name = "newer"; await check.newer()
                case 9:
                    guard let item = store.items.randomElement(using: &dice) else { continue }
                    name = "delete and undo"
                    store.deleteFromPanel([item], confirmPermanent: { true }, beforeRemoval: {})
                    await store.panelEdits.tail?.value
                    if Bool.random(using: &dice) {
                        store.undoPanelDeletion { _ in }
                        await store.panelEdits.tail?.value
                    }
                case 10:
                    name = "jump"
                    _ = Bool.random(using: &dice) ? await store.jumpToTrueListTail() : await store.jumpToTrueListHead()
                default:
                    guard let id = whole.randomElement(using: &dice) else { continue }
                    name = "delete elsewhere"
                    await store.deleteItemById(id: id)
                }
                try await check.checkWindow("\(kind)run \(run), step \(step), \(name)")
            }
            check.close()
        }
    }
}
#endif
