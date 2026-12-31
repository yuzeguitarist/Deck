// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import Carbon.HIToolbox

extension PanelCheck {
    static func undoDeletion(_ manager: DeckSQLManager) async throws {
        DeckUserDefaults.deleteConfirmation = false
        let pasteboard = ClipboardService.shared.pasteboard
        let before = pasteboard.changeCount
        for layout in LayoutMode.allCases {
            try await open(layout)
            viewModel.focusArea = .history
            let original = store.items.compactMap(\.id)
            guard let first = store.items.first else { throw Failure(description: "no clips to delete") }
            try await press(KeyCode.delete, "\u{7F}")
            guard await MemOptBenchmark.wait(5, { store.items.compactMap(\.id) == Array(original.dropFirst()) }) else {
                throw Failure(description: "\(layout) did not delete the first clip")
            }
            expect(await manager.fetchRow(uniqueId: first.uniqueId) == nil, "the clip is still in the database")
            try await press(UInt16(kVK_ANSI_Z), "z", .command)
            guard await MemOptBenchmark.wait(5, { store.items.compactMap(\.id) == original }) else {
                throw Failure(description: "⌘Z did not restore the deleted clip in \(layout)")
            }
            expect(await manager.fetchRow(uniqueId: first.uniqueId) != nil, "⌘Z only restored the card")
            expect(viewModel.focusedHistoryItemID == first.id, "⌘Z lost focus on the restored clip in \(layout)")

            let started = UnfinishedWork.begun
            try postKey(KeyCode.delete, "\u{7F}")
            try postKey(UInt16(kVK_ANSI_Z), "z", .command)
            guard await MemOptBenchmark.wait(5, {
                UnfinishedWork.begun >= started + 2 && store.panelEdits.tail == nil && store.items.compactMap(\.id) == original
            }) else { throw Failure(description: "⌘Z during deletion lost the clip in \(layout)") }
        }
        try await checkUndoFocus()
        try await checkUndoFilter()
        try await checkUndoSelection()
        try await checkDeletionConfirmation(manager)
        expect(pasteboard.changeCount == before, "undoing a deletion wrote to the clipboard")
        try await press(KeyCode.delete, "\u{7F}")
        await store.panelEdits.tail?.value
        expect(store.panelEdits.history.bytes > 0, "missing deletion before closing")
        panel.setPresented(false, animated: false)
        guard await MemOptBenchmark.wait(5, { !store.isPanelActive && store.panelEdits.history.bytes == 0 }) else {
            throw Failure(description: "closing the panel kept a deleted clip")
        }
        expect(!store.undoPanelDeletion { _ in }, "a closed panel accepted undo")
        print("MEMOPT_UNDO_PANEL layouts=\(LayoutMode.allCases.count) items=\(itemCount)")
    }

    private static func checkUndoFocus() async throws {
        let original = store.items.compactMap(\.id)
        try await press(KeyCode.delete, "\u{7F}")
        await store.panelEdits.tail?.value
        try await press(UInt16(kVK_ANSI_Z), "z", [.command, .shift])
        viewModel.focusArea = .search
        try await settle()
        try await press(UInt16(kVK_ANSI_Z), "z", .command)
        viewModel.focusArea = .history
        viewModel.isEditingItemTitle = true
        try await press(UInt16(kVK_ANSI_Z), "z", .command)
        viewModel.isEditingItemTitle = false
        viewModel.editingTagId = viewModel.selectedTagId
        try await press(UInt16(kVK_ANSI_Z), "z", .command)
        viewModel.editingTagId = nil
        expect(store.items.compactMap(\.id) == Array(original.dropFirst()), "a text editor or a different shortcut undid deletion")
        try await press(KeyCode.delete, "\u{7F}")
        await store.panelEdits.tail?.value
        expect(store.items.compactMap(\.id) == Array(original.dropFirst(2)), "the next delete missed its neighbour")
        for expected in [Array(original.dropFirst()), original] {
            try await press(UInt16(kVK_ANSI_Z), "z", .command)
            await store.panelEdits.tail?.value
            expect(store.items.compactMap(\.id) == expected, "successive deletes did not undo newest first")
        }
    }

    private static func checkUndoFilter() async throws {
        func search(_ query: String, expecting count: Int) async throws {
            viewModel.query = query
            viewModel.onSearchChanged(debounceInput: false)
            viewModel.flushPendingSearch()
            guard await MemOptBenchmark.wait(10, { !viewModel.hasPendingSearch && store.items.count == count }) else {
                throw Failure(description: "\(query) found \(store.items.count) instead of \(count) clips")
            }
            viewModel.focusArea = .history
            try await settle()
        }
        let first = try item(3)
        try await search("Item 3:", expecting: 1)
        for changeFilter in [false, true] {
            try await press(KeyCode.delete, "\u{7F}")
            await store.panelEdits.tail?.value
            expect(store.items.isEmpty, "deleting the only search result left a card")
            if changeFilter { try await search("Item 4:", expecting: 1) }
            try await press(UInt16(kVK_ANSI_Z), "z", .command)
            await store.panelEdits.tail?.value
            guard await MemOptBenchmark.wait(10, { !viewModel.hasPendingSearch && store.items.count == 1 }) else {
                throw Failure(description: "undo left the search empty for \(viewModel.query)")
            }
            let expected = changeFilter ? "Item 4:" : "Item 3:"
            expect(viewModel.query == expected && store.items.first?.searchText.hasPrefix(expected) == true, "undo changed the filter")
            expect(viewModel.focusedHistoryItemID == store.items.first?.id, "undo lost the only search result")
        }
        try await search("", expecting: itemCount)
        expect(store.items.contains { $0.id == first.id }, "undo under a different filter lost the original clip")
        try await search("Item 3:", expecting: 1)
        try await press(KeyCode.delete, "\u{7F}")
        await store.panelEdits.tail?.value
        try await search("order", expecting: 4)
        let next = viewModel.layoutMode == .horizontal ? KeyCode.rightArrow : KeyCode.downArrow
        try await press(next, "")
        let focused = viewModel.focusedHistoryItemID
        expect(focused != nil && focused != store.items.first?.id, "the search needs a selection away from the top")
        try await press(UInt16(kVK_ANSI_Z), "z", .command)
        await store.panelEdits.tail?.value
        guard await MemOptBenchmark.wait(10, { !viewModel.hasPendingSearch }) else { throw Failure(description: "search did not finish") }
        try await settle()
        expect(viewModel.focusedHistoryItemID == focused, "undo outside the filter moved the current selection")
        try await search("", expecting: itemCount)
    }

    private static func checkUndoSelection() async throws {
        let original = store.items.compactMap(\.id)
        let selected = try [item(7), item(1), item(5)]
        let marks = selected.compactMap(\.id)
        store.deleteFromPanel(selected, confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        expect(store.items.compactMap(\.id) == original.filter { !marks.contains($0) }, "a multi-delete left a selected clip")
        try await press(UInt16(kVK_ANSI_Z), "z", .command)
        await store.panelEdits.tail?.value
        expect(store.items.compactMap(\.id) == original, "a multi-delete did not undo in one step")
        expect(viewModel.markedItemIDs == marks && viewModel.focusedHistoryItemID == marks.last, "undo lost the selection order")
        viewModel.markedItemIDs = []
    }

    private static func checkDeletionConfirmation(_ manager: DeckSQLManager) async throws {
        func answer(_ choice: NSApplication.ModalResponse) async throws {
            let reply = Timer(timeInterval: 0.1, repeats: true) { _ in
                MainActor.assumeIsolated {
                    if let alert = NSApp.modalWindow {
                        alert.alphaValue = 0
                        NSApp.stopModal(withCode: choice)
                    }
                }
            }
            reply.fireDate = .distantPast
            RunLoop.main.add(reply, forMode: .modalPanel)
            defer { reply.invalidate() }
            try await press(KeyCode.delete, "\u{7F}")
            await store.panelEdits.tail?.value
        }
        try await open(.horizontal)
        viewModel.focusArea = .history
        let original = store.items.compactMap(\.id)
        expect(viewModel.focusedHistoryItemID == original.first, "confirmation needs focus on the first clip")
        DeckUserDefaults.deleteConfirmation = true
        try await answer(.alertSecondButtonReturn)
        expect(store.items.compactMap(\.id) == original && !store.canUndoPanelDeletion, "cancel created an undo step")
        DeckUserDefaults.deleteConfirmation = false
        try await press(KeyCode.rightArrow, "\u{F703}", .shift)
        expect(viewModel.markedItemIDs == Array(original.prefix(2)), "the two clips were not marked before deleting")
        try await answer(.alertFirstButtonReturn)
        expect(store.items.compactMap(\.id) == Array(original.dropFirst(2)), "multi-delete confirmation did not delete the selection")
        try await press(UInt16(kVK_ANSI_Z), "z", .command)
        await store.panelEdits.tail?.value
        expect(store.items.compactMap(\.id) == original && viewModel.markedItemIDs == Array(original.prefix(2)),
               "undo after confirmation lost the selection")
        viewModel.markedItemIDs = []

        let folder = URL(fileURLWithPath: manager.getStorageDirectory()).appendingPathComponent(LANReceivedCleanup.folderComponent)
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("received.txt")
        let data = Data(file.path.utf8)
        try data.write(to: file)
        let clip = ClipboardItem(pasteboardType: .fileURL, data: data, previewData: nil, timestamp: Int64(Date().timeIntervalSince1970),
                                 appPath: "", appName: "Files", searchText: file.path, contentLength: data.count)
        let id = await manager.insert(item: clip, scheduleSemanticEmbedding: false)
        await store.loadInitialData()
        try await settle()
        guard id > 0, viewModel.focusedHistoryItemID == id else { throw Failure(description: "missing received file") }
        try await answer(.alertSecondButtonReturn)
        expect(store.items.first?.id == id && FileManager.default.fileExists(atPath: file.path), "cancel removed a file")
        try await answer(.alertFirstButtonReturn)
        expect(!store.canUndoPanelDeletion && store.items.compactMap(\.id) == original && !FileManager.default.fileExists(atPath: file.path),
               "permanent deletion left the file or an invalid undo")
    }
}
#endif
