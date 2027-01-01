// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
@preconcurrency import SQLite
import SwiftUI

extension PanelCheck {
    static func historyEdits(_ manager: DeckSQLManager) async throws {
        guard let root = MemOptIsolation.storageRoot else { throw Failure(description: "no isolated history") }
        func clip(_ text: String, title: String? = nil, tag: Int = -1) -> ClipboardItem {
            ClipboardItem(pasteboardType: .string, data: Data(text.utf8), previewData: nil,
                          timestamp: Int64(Date().timeIntervalSince1970), appPath: "", appName: "Deck",
                          customTitle: title, searchText: text, contentLength: text.utf16.count, tagId: tag)
        }

        let first = await manager.insert(item: clip("original"), scheduleSemanticEmbedding: false)
        guard first > 0 else {
            throw Failure(description: "the first clip could not be saved")
        }
        store.isPanelActive = true
        await store.loadInitialData()
        try await editedCard()

        store.isPanelActive = false
        let captured = await withCheckedContinuation { saved in
            store.insertItem(clip("captured while closed"), completion: { saved.resume(returning: $0) },
                             shouldScheduleSemanticEmbedding: false)
        }
        guard let capturedID = captured.id, capturedID > 0 else { throw Failure(description: "the new clip could not be saved") }
        let closed = await DeckQuickPasteResolver.displayItemsForQuickPasteResolvingHistory(dataStore: store)
        expect(closed.first?.id == captured.id, "closed-panel quick paste returned \(closed.first?.searchText ?? "nothing")")
        store.recentItemsCache.removeAll()
        let cold = await DeckQuickPasteResolver.displayItemsForQuickPasteResolvingHistory(dataStore: store)
        expect(cold.first?.id == captured.id, "closed-panel quick paste without a cache returned \(cold.first?.searchText ?? "nothing")")
        store.isPanelActive = true
        store.items = []
        let empty = await DeckQuickPasteResolver.displayItemsForQuickPasteResolvingHistory(dataStore: store)
        expect(empty.isEmpty, "quick paste chose a hidden result for an empty list")
        store.isPanelActive = false

        guard let prior = await store.fetchItems(ids: [first]).first else { throw Failure(description: "no clip before switch") }
        let saveFromPriorHistory = ClipItemEditing.saveAction(for: prior)
        try await storageSelection(root: root, manager: manager, capturedID: capturedID)
        expect(!(await saveFromPriorHistory("previous editor")), "the old editor changed the newly opened history")
        expect(await store.fetchItems(ids: [first]).first?.searchText == "edited", "switching histories changed the edited row")
        guard let current = await store.fetchItems(ids: [first]).first else { throw Failure(description: "no clip after switch") }
        let earlier = ClipItemEditing.saveAction(for: current)
        let later = ClipItemEditing.saveAction(for: current)
        expect(await later("newer version"), "could not save the new version")
        expect(!(await earlier("older version")), "an older editor overwrote a newer version of the same row")
        try await editDuringSave(submitted: "first", draft: "first draft")
        try await editDuringSave(submitted: "changed", draft: "original")
        // These are canonically equivalent in Swift but contain different bytes in a saved clip.
        try await editDuringSave(submitted: "\u{212B}", draft: "\u{00C5}")

        // The first save folds this clip into another. The second must update the surviving record.
        let source = clip("original", title: "Source", tag: DeckTag.importantTagId)
        let target = clip("existing text", title: "Destination")
        let sourceID = await manager.insert(item: source, scheduleSemanticEmbedding: false)
        let targetID = await manager.insert(item: target, scheduleSemanticEmbedding: false)
        guard let original = await store.fetchItems(ids: [sourceID]).first, targetID > 0 else {
            throw Failure(description: "could not store both clips for the merge")
        }
        let draft = "additional typing"
        try await editDuringSave(submitted: target.searchText, draft: draft, saveText: ClipItemEditing.saveAction(for: original))
        let persisted = await store.fetchItems(ids: [sourceID, targetID])
        expect(persisted.count == 1 && persisted.first?.id == targetID, "the merge did not keep the existing row")
        expect(persisted.first?.searchText == draft, "the draft could not be saved after a merge")
        expect(persisted.first?.customTitle == target.customTitle && persisted.first?.tagId == source.tagId,
               "the surviving row lost its title or inherited tag")
    }

    private static func editedCard() async throws {
        DeckUserDefaults.contextAwareEnabled = true
        viewModel.isPanelPinned = true
        defer {
            DeckUserDefaults.contextAwareEnabled = false
            viewModel.isPanelPinned = false
        }
        guard let window = panel.window, let original = store.items.first,
              let snapshot = ContextAwareService.shared.makeRankingSnapshot(for: .current, preferredTypes: ["text"]) else {
            throw Failure(description: "no context for the history")
        }
        viewModel.layoutMode = .horizontal
        let history = NSHostingView(rootView: HistoryListView(contextSnapshot: snapshot))
        window.contentView = history
        panel.applyWindowLevelPreference()
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        func card(in view: NSView) -> HorizontalHistoryCardView? {
            if let card = view as? HorizontalHistoryCardView, card.item?.id == original.id { return card }
            return view.subviews.lazy.compactMap { card(in: $0) }.first
        }
        func preview() -> ClipboardItem? {
            window.childWindows?.compactMap {
                ($0.contentView as? NSHostingView<PreviewWindowContentWrapper>)?.rootView.viewModel.item
            }.first
        }
        guard await MemOptBenchmark.wait(5, { card(in: history)?.item?.searchText == "original" }) else {
            throw Failure(description: "the original card did not appear")
        }
        card(in: history)?.onTogglePreview?(original.id)
        guard await MemOptBenchmark.wait(5, { preview()?.searchText == "original" }) else {
            throw Failure(description: "the original preview did not open")
        }
        guard await store.replaceText(of: original, with: "edited") != nil, store.items.first?.id == original.id else {
            throw Failure(description: "the edited clip did not keep its place")
        }
        _ = await MemOptBenchmark.wait(5, { card(in: history)?.item?.searchText == "edited" && preview()?.searchText == "edited" })
        expect(card(in: history)?.item?.searchText == "edited", "context-aware card still shows \(card(in: history)?.item?.searchText ?? "nothing")")
        expect(preview()?.searchText == "edited", "open preview still shows \(preview()?.searchText ?? "nothing")")

        // A synced clip can also gain a source without changing the text or the row.
        let newer = ClipboardItem(pasteboardType: .string, data: Data("edited".utf8), previewData: nil,
                                  timestamp: original.timestamp, appPath: "", appName: "Other source",
                                  searchText: "edited", contentLength: "edited".count)
        newer.id = original.id
        guard newer.uniqueId == store.items.first?.uniqueId else { throw Failure(description: "source edit changed clip identity") }
        store.items[0] = newer
        _ = await MemOptBenchmark.wait(5, { card(in: history)?.item?.appName == newer.appName && preview()?.appName == newer.appName })
        expect(card(in: history)?.item?.appName == newer.appName, "same-content card shows stale source")
        expect(preview()?.appName == newer.appName, "same-content preview shows stale source")
    }

    private static func storageSelection(root: String, manager: DeckSQLManager, capturedID: Int64) async throws {
        let source = manager.getStorageDirectory()
        let settings = StorageSettingsView(useCustomStorage: true, customPath: root)
        expect(settings.currentStoragePath == source, "storage usage includes siblings of the Deck folder")
        let parent = URL(fileURLWithPath: root).appendingPathComponent(UUID().uuidString)
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath()
        guard home.path.hasPrefix(FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/"),
              let standard = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              standard.resolvingSymlinksInPath().path.hasPrefix(home.path + "/") else {
            throw Failure(description: "default folder is not isolated")
        }
        let records = SQLite.Table("ClipboardHistory")
        let captured = records.filter(Col.id == capturedID)
        let reader = try Connection(manager.databasePaths(for: source).dbPath, readonly: true)
        try reader.execute("BEGIN")
        let prior = try reader.pluck(captured)?.get(Col.customTitle)
        let title = UUID().uuidString
        await manager.updateCustomTitle(id: capturedID, customTitle: title)
        for folder in [parent, standard] {
            let destination = folder.appendingPathComponent("Deck").path
            try settings.migrateDatabase(from: source, to: destination)
            let db = URL(fileURLWithPath: manager.databasePaths(for: destination).dbPath)
            do {
                let copy = try Connection(db.path)
                expect(try copy.scalar(records.count) == 2, "the current history did not reach an empty destination")
                expect(try copy.pluck(captured)?.get(Col.customTitle) == title, "migration skipped a committed WAL edit")
                _ = manager.registerStaticVec(on: copy, role: "other history")
                try copy.run(records.filter(Col.id == capturedID).delete())
            }
            do {
                try settings.migrateDatabase(from: source, to: destination)
                expect(false, "switching to an occupied \(folder == standard ? "default" : "custom") folder proceeded without a choice")
            } catch StorageSettingsView.StorageMigrationError.existingHistory {}
            let reopened = try Connection(db.path, readonly: true)
            expect(try reopened.scalar(records.count) == 1, "copying replaced the other history")
        }
        expect(try reader.pluck(captured)?.get(Col.customTitle) == prior, "migration disturbed the active reader")
        try reader.execute("COMMIT")
        let usage = await StorageSettingsView.calculateStorageSizeOffMain(path: settings.currentStoragePath)
        expect(await StorageSettingsView.calculateStorageSizeOffMain(path: source) == usage, "the other history changed the reported size")

        DeckUserDefaults.useCustomStorage = true
        DeckUserDefaults.customStoragePath = root
        let generation = manager.currentStorageGeneration
        var choices = 0
        settings.switchStorage(to: nil) { choices += 1; return false }
        expect(choices == 1 && DeckUserDefaults.useCustomStorage && DeckUserDefaults.customStoragePath == root,
               "canceling the default switch lost the custom folder")
        expect(manager.currentStorageGeneration == generation, "canceling the switch reloaded the history")
        settings.switchStorage(to: nil) { choices += 1; return true }
        expect(choices == 2 && !DeckUserDefaults.useCustomStorage && DeckUserDefaults.customStoragePath == nil,
               "opening the default history kept the custom folder")
        expect(manager.currentStorageGeneration != generation, "opening the default history did not reload")
        let other = try Connection(manager.databasePaths(for: standard.appendingPathComponent("Deck").path).dbPath)
        let current = try Connection(manager.databasePaths(for: source).dbPath)
        expect(try other.scalar(records.count) == 1 && current.scalar(records.count) == 2, "opening modified one of the histories")
    }

    private static func editDuringSave(
        submitted: String, draft: String, saveText: @escaping (String) async -> Bool = { _ in true }
    ) async throws {
        var saving: CheckedContinuation<Void, Never>?
        var writes: [String] = []
        let editor = TextEditorWindow.shared
        editor.show(name: "Pending save", icon: nil, text: "original") { text in
            writes.append(text)
            let saved = await saveText(text)
            await withCheckedContinuation { saving = $0 }
            return saved
        }
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Pending save" }),
              await MemOptBenchmark.wait(5, { window.firstResponder is NSTextView }),
              let text = window.firstResponder as? NSTextView, text === textView(in: window.contentView) else {
            throw Failure(description: "the editor did not receive focus")
        }
        func save() async throws {
            window.performClose(nil)
            guard await MemOptBenchmark.wait(5, { window.attachedSheet?.isVisible == true }), let sheet = window.attachedSheet else {
                throw Failure(description: "the editor did not ask about changes")
            }
            window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
            guard await MemOptBenchmark.wait(5, { saving != nil && window.attachedSheet == nil }) else {
                throw Failure(description: "the save did not start with the sheet dismissed")
            }
        }
        text.insertText(submitted, replacementRange: NSRange(location: 0, length: text.string.utf16.count))
        try await save()
        text.insertText(draft, replacementRange: NSRange(location: 0, length: text.string.utf16.count))
        expect(!editor.windowShouldClose(window), "the editor allowed close before saving finished")
        expect(!editor.closeIfUnchanged(), "the pending editor could be dismissed")
        saving?.resume()
        saving = nil
        try await settle()
        expect(editor.isOpen && text.string.utf8.elementsEqual(draft.utf8), "saving the first edit discarded later typing")
        if editor.isOpen {
            try await save()
            saving?.resume()
            expect(await MemOptBenchmark.wait(5, { !editor.isOpen }), "the editor stayed open after saving the draft")
        }
        expect(writes.map { Data($0.utf8) } == [Data(submitted.utf8), Data(draft.utf8)], "the editor saved \(writes)")
    }
}
#endif
