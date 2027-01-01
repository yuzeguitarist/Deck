// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import os.lock
@preconcurrency import SQLite

extension MemOptBenchmark {
    @MainActor
    static func checkHistoryMutations(manager: DeckSQLManager) async throws {
        guard MemOptIsolation.isActive, await manager.count() == 0 else {
            throw BenchError("history checks need empty isolated storage")
        }
        let store = DeckDataStore.shared
        var failures: [String] = []
        func check(_ passed: Bool, _ message: String) {
            if !passed { failures.append(message) }
        }

        func save(_ item: ClipboardItem) async -> ClipboardItem {
            await withCheckedContinuation { saved in
                store.insertItem(item, completion: { saved.resume(returning: $0) }, shouldScheduleSemanticEmbedding: false)
            }
        }

        // Advance the same scheduler used by Smart Rules while the database changes under its deadline.
        func expire(_ id: Int64, after change: () async throws -> Void) async throws {
            let clock = OSAllocatedUnfairLock(initialState: Date())
            let wake = AsyncStream<Void>.makeStream()
            let scheduler = AutoDeleteScheduler(
                nowProvider: { clock.withLock { $0 } },
                sleepHandler: { _ in for await _ in wake.stream { break } }
            )
            await scheduler.schedule(itemId: id, minutes: 1)
            try await change()
            clock.withLock { $0.addTimeInterval(60) }
            wake.continuation.finish()
            guard await wait(5, { !scheduler.hasPendingSync }) else { throw BenchError("expiry did not complete") }
        }

        let retained = await save(.makeFromCLI(text: "before restore", tagId: -1))
        guard let id = retained.id, id > 0 else { throw BenchError("could not save restore fixture") }
        let shortText = "before restore and paste"
        let oneUse = ClipboardItem(
            pasteboardType: .string, data: Data(shortText.utf8), previewData: nil, timestamp: retained.timestamp,
            appPath: "", appName: "", searchText: shortText, contentLength: shortText.utf16.count, isTemporary: true
        )
        guard let oldID = await save(oneUse).id, let oldPaste = await store.fetchItems(ids: [oldID]).first else {
            throw BenchError("could not load a temporary clip before restore")
        }
        let backupEnabled = MemOptIsolation.isRecoveryBackupEnabled
        MemOptIsolation.isRecoveryBackupEnabled = true
        defer { MemOptIsolation.isRecoveryBackupEnabled = backupEnabled }
        manager.createDatabaseRecoveryBackupNow(synchronous: true)
        guard await store.replaceText(of: retained, with: "after backup") != nil else { throw BenchError("could not edit restore fixture") }
        try await expire(id) {
            guard manager.restoreDatabaseRecoveryBackupNow(),
                  await store.fetchItems(ids: [id]).first?.searchText == "before restore" else {
                throw BenchError("could not restore a different clip with the same row number")
            }
        }
        check(await manager.fetch(id: id) != nil, "a deadline deleted a clip in the restored history")

        let repeated = "redwood trail"
        let original = ClipboardItem.makeFromCLI(text: repeated, tagId: DeckTag.importantTagId)
        original.customTitle = "North entrance"
        let first = await save(original)
        let duplicate = await save(.makeFromCLI(text: repeated, tagId: -1))
        guard let repeatedID = duplicate.id, repeatedID > 0, repeatedID == first.id,
              let persisted = await store.fetchItems(ids: [repeatedID]).first else { throw BenchError("recopy did not merge") }
        let rules = SmartRuleService.shared
        rules.applyActions([.autoDelete(1)], to: duplicate)
        guard await wait(5, { UnfinishedWork.isEmpty }) else { throw BenchError("rule did not finish") }
        check(duplicate.tagId == DeckTag.importantTagId && persisted.tagId == duplicate.tagId && !rules.hasPendingAutoDeletesSync,
              "recopy exposed an Important clip to auto-delete")
        check(persisted.customTitle == "North entrance" && duplicate.customTitle == persisted.customTitle,
              "recopy lost the custom title")
        rules.cancelAutoDeletion(itemId: repeatedID)
        let expiring = await save(.makeFromCLI(text: "tagged before deadline", tagId: -1))
        guard let expiringID = expiring.id else { throw BenchError("missing expiry fixture") }
        try await expire(expiringID) { await manager.updateItemTags(ids: [expiringID], tagId: DeckTag.importantTagId) }
        check(await manager.fetch(id: expiringID) != nil, "a deadline ignored a later tag")
        guard let eligible = await save(.makeFromCLI(text: "scheduled", tagId: -1)).id else {
            throw BenchError("missing eligible fixture")
        }
        try await expire(eligible) {}
        check(await manager.fetch(id: eligible) == nil, "an eligible clip survived its deadline")

        let temporary = ClipboardItem.makeFromCLI(text: "cobalt meadow", tagId: -1)
        temporary.isTemporary = true
        guard let temporaryID = await save(temporary).id else { throw BenchError("missing temporary fixture") }
        store.setPanelActive(true)
        await store.loadInitialData()
        store.search(keyword: "cobalt", typeFilter: nil, tagId: -1, ruleFilters: .init(), searchMode: .exact)
        try await store.searchTask?.value
        guard store.items.first?.id == temporaryID else { throw BenchError("missing temporary search hit") }
        store.updateItemTemporary(itemId: temporaryID, isTemporary: false)
        store.updateItemTag(itemId: temporaryID, tagId: DeckTag.importantTagId)
        guard await wait(5, {
            manager.withReadDB { db, table in
                try db.scalar(table.filter(Col.id == temporaryID && !Col.isTemporary && Col.tagId == DeckTag.importantTagId).exists)
            } == true
        }) else { throw BenchError("the temporary and tag edits did not persist") }
        store.setPanelActive(false)
        let recent = await store.fetchRecentItems(limit: 1, types: []).first
        check(recent?.id == temporaryID && recent?.isTemporary == false && recent?.tagId == DeckTag.importantTagId,
              "the recent list still offered a permanent clip as temporary")
        await store.deleteItemById(id: temporaryID)
        check(await store.fetchRecentItems(limit: 1, types: []).first?.id != temporaryID,
              "the recent list still offered a deleted clip")

        // A caller can retain a detached temporary item after the user has made it permanent.
        let board = ClipboardService.shared.pasteboard
        guard board.name != .general, ProcessInfo.processInfo.environment["DECK_MEMOPT_PASTEBOARD"] == board.name.rawValue else {
            throw BenchError("history checks need a private pasteboard")
        }
        defer { board.releaseGlobally() }
        let former = ClipboardItem.makeFromCLI(text: "formerly temporary", tagId: -1)
        let singleUse = ClipboardItem.makeFromCLI(text: "single use", tagId: -1)
        former.isTemporary = true
        singleUse.isTemporary = true
        guard let formerID = await save(former).id, let singleUseID = await save(singleUse).id,
              let detached = await store.fetchItems(ids: [formerID]).first, detached.isTemporary else {
            throw BenchError("missing temporary paste fixtures")
        }
        await manager.updateItemTemporary(id: formerID, isTemporary: false)
        store.setPanelActive(true)
        await store.loadInitialData()
        store.search(keyword: "redwood", typeFilter: nil, tagId: -1, ruleFilters: .init(), searchMode: .exact)
        try await store.searchTask?.value
        store.setPanelActive(false)
        DeckViewModel.shared.pasteItemWithoutPresenting(detached, pasteboardOnly: true)
        guard board.string(forType: .string) == detached.searchText else { throw BenchError("missing first paste") }
        let pasted = await store.fetchRecentItems(limit: Const.pageSize, types: []).first { $0.id == formerID }
        check(pasted?.isTemporary == false, "pasting an old object restored its outdated temporary flag")
        DeckViewModel.shared.pasteItemWithoutPresenting(oldPaste, pasteboardOnly: true)
        guard board.string(forType: .string) == shortText else { throw BenchError("missing paste from the previous history") }
        DeckViewModel.shared.pasteItemWithoutPresenting(singleUse, pasteboardOnly: true)
        guard board.string(forType: .string) == singleUse.searchText, await wait(5, {
            manager.withReadDB { db, table in try db.scalar(table.filter(Col.id == singleUseID).exists) } == false
        }) else { throw BenchError("an eligible temporary clip survived its paste") }
        check(await manager.fetch(id: formerID) != nil, "a stale paste removed a permanent clip")
        check(await manager.fetch(id: oldID) != nil, "a paste from the old history removed its restored counterpart")

        let count = Const.pageSize + Const.pageSize / 2
        var ids: [Int64] = []
        for index in 0..<count {
            let item = ClipboardItem.makeFromCLI(text: "sandstone trail \(index)", tagId: -1)
            ids.append(await manager.insert(item: item, scheduleSemanticEmbedding: false))
        }
        store.setPanelActive(true)
        var filters = SearchRuleFilters()
        filters.excludeLanguages = [.swift]
        store.search(keyword: "", typeFilter: nil, tagId: -1, ruleFilters: filters, searchMode: .exact)
        try await store.searchTask?.value
        guard await store.jumpToTrueListTail() else { throw BenchError("jump to oldest rule match failed") }
        let loadedNewer = await store.loadNewerPageBeforeCurrentWindow()
        check(loadedNewer && store.items.compactMap(\.id).filter(Set(ids).contains) == ids.reversed(),
              "jumping to the oldest rule match made newer hits inaccessible")

        store.search(keyword: "sandstone", typeFilter: nil, tagId: -1, ruleFilters: .init(), searchMode: .exact)
        try await store.searchTask?.value
        guard store.items.count == Const.pageSize, let removed = store.items[1].id,
              await store.replaceText(of: store.items[1], with: store.items[2].searchText) != nil else {
            throw BenchError("could not merge search hits")
        }
        store.loadNextPage()
        await store.paginationTask?.value
        check(store.items.compactMap(\.id) == ids.reversed().filter { $0 != removed },
              "paging after merging search hits lost, duplicated or reordered a clip")
        store.setPanelActive(false)
        guard failures.isEmpty else { throw BenchError(failures.joined(separator: "\n")) }
        print("MEMOPT_HISTORY_MUTATIONS_OK")
    }
}
#endif
