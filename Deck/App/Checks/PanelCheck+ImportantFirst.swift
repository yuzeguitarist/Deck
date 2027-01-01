// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import Carbon.HIToolbox

/// The Important clips stand before the history, and the hands keep their habits. `DECK_MEMOPT_RUN=important-first` checks
/// everything, and with `-horizontal`, `-vertical`, `-compact` or `-changes` after it one part. `-pictures` only takes
/// pictures of the marks, in both appearances.
extension PanelCheck {
    private static let word = String(localized: "重要")
    /// Yesterday, since closing the panel removes what is older than the history is kept.
    private static var clock = Int64(Date().timeIntervalSince1970) - 86_400

    static func importantFirst(_ manager: DeckSQLManager, part: Substring, _ folder: URL?) async throws {
        if part == "-pictures" {
            guard let folder else { throw Failure(description: "the pictures need DECK_MEMOPT_OUTPUT") }
            return try await pictures(manager, folder)
        }
        guard ["", "-horizontal", "-vertical", "-compact", "-changes"].contains(part) else { throw Failure(description: "important-first has no part \(part)") }
        func isWanted(_ name: String) -> Bool { part.isEmpty || part == "-" + name }
        for (name, layout) in [("horizontal", LayoutMode.horizontal), ("vertical", .vertical), ("compact", .vertical)] where isWanted(name) {
            viewModel.usesCompactRows = name == "compact"
            try await few(manager, layout, name)
            try await newestIsImportant(manager, layout, name)
            try await many(manager, layout, name)
        }
        viewModel.usesCompactRows = false
        guard isWanted("changes") else { return }
        try await marking(manager)
        try await marks(manager)
        try await pinned(manager)
        try await ranking(manager)
        try await queue(manager)
    }

    // MARK: - The history and what is on the screen

    /// Stores clips, the oldest first, and returns their numbers. `!` begins an important one.
    private static func store(_ texts: [String], _ manager: DeckSQLManager) async throws -> [Int64] {
        var ids: [Int64] = []
        for text in texts {
            clock += 1
            let item = ClipboardItem(
                pasteboardType: .string, data: Data(text.utf8), previewData: nil, timestamp: clock, appPath: "/System/Applications/Notes.app",
                appName: "Notes", searchText: text, contentLength: text.utf16.count, tagId: text.hasPrefix("!") ? DeckTag.importantTagId : -1
            )
            ids.append(await manager.insert(item: item, scheduleSemanticEmbedding: false))
        }
        guard !ids.contains(where: { $0 <= 0 }) else { throw Failure(description: "could not store the clips") }
        return ids
    }

    private static func fill(_ texts: [String], _ manager: DeckSQLManager) async throws -> [Int64] {
        if panel.window?.isVisible == true {
            panel.setPresented(false, animated: false)
            guard await MemOptBenchmark.wait(5, { !store.isPanelActive }) else { throw Failure(description: "the panel does not close") }
        }
        _ = store.clearHistoryAndReset()
        return try await store(texts, manager)
    }

    private static func present(_ layout: LayoutMode) async throws {
        if viewModel.layoutMode != layout {
            // The list of the other layout is there for a moment after closing. When it goes, it takes the selection with it.
            guard await MemOptBenchmark.wait(5, { viewModel.focusedHistoryItemID == nil }) else { throw Failure(description: "the list of the other layout stays") }
            viewModel.layoutMode = layout
        }
        panel.applyWindowLevelPreference()
        panel.setPresented(true, animated: false)
    }

    private static func show(_ layout: LayoutMode) async throws {
        try await present(layout)
        guard await MemOptBenchmark.wait(10, { store.isPanelActive && !store.items.isEmpty && !store.isPreparingInitialPresentation && viewModel.focusedHistoryItemID != nil }) else {
            throw Failure(description: "the panel does not open in \(layout), active \(store.isPanelActive), \(store.items.count) clips, preparing \(store.isPreparingInitialPresentation), selected \(viewModel.focusedHistoryItemID ?? 0)")
        }
        try await settle(500)
    }

    private static var clip: NSClipView? {
        guard let content = panel.window?.contentView else { return nil }
        return views(of: HistoryStripView.self, in: content).first?.scrollView.contentView
            ?? views(of: VerticalHistoryStripView.self, in: content).first?.scrollView.contentView
    }

    /// The clips whose whole card or row is between the edges of the list, in their order.
    private static func inSight() -> [Int64] {
        guard let clip else { return [] }
        let cards = views(of: HorizontalHistoryCardView.self, in: clip).filter { !$0.isHidden && $0.alphaValue == 1 }
            .map { ($0.item?.id, $0.convert($0.cardRect, to: clip)) }
        let rows = views(of: VerticalHistoryRowView.self, in: clip).filter { !$0.isHidden && $0.alphaValue == 1 }
            .map { ($0.currentItem?.id, $0.convert($0.bounds, to: clip)) }
        var space = clip.bounds
        if viewModel.layoutMode == .vertical {
            space.origin.y += Const.verticalFloatingTopBarReservedHeight - Const.space4
            space.size.height -= Const.verticalFloatingTopBarReservedHeight - Const.space4 + 50
        }
        return (cards + rows).filter { space.insetBy(dx: -1, dy: -1).contains($0.1) }.sorted { ($0.1.minX, $0.1.minY) < ($1.1.minX, $1.1.minY) }.compactMap(\.0)
    }

    /// Where the card or row of a clip is on the screen, from the corner of the list.
    private static func place(of id: Int64) -> CGPoint? {
        guard let clip else { return nil }
        let cards: [NSView] = views(of: HorizontalHistoryCardView.self, in: clip).filter { !$0.isHidden && $0.item?.id == id }
        let rows: [NSView] = views(of: VerticalHistoryRowView.self, in: clip).filter { !$0.isHidden && $0.currentItem?.id == id }
        return (cards + rows).first.map { $0.convert($0.bounds, to: clip).origin }.map { CGPoint(x: $0.x - clip.bounds.minX, y: $0.y - clip.bounds.minY) }
    }

    private static func badges() -> [Int64: Int] {
        guard let clip else { return [:] }
        let cards = views(of: HorizontalHistoryCardView.self, in: clip).filter { !$0.isHidden }.map { ($0.item?.id, $0.quickPasteNumber) }
        let rows = views(of: VerticalHistoryRowView.self, in: clip).filter { !$0.isHidden }.map { ($0.currentItem?.id, $0.currentQuickPasteNumber) }
        return Dictionary((cards + rows).compactMap { id, number in id.flatMap { id in number.map { (id, $0) } } }) { first, _ in first }
    }

    private static func label(of id: Int64) -> String? {
        guard let clip else { return nil }
        let cards: [NSView] = views(of: HorizontalHistoryCardView.self, in: clip).filter { !$0.isHidden && $0.item?.id == id }
        let rows: [NSView] = views(of: VerticalHistoryRowView.self, in: clip).filter { !$0.isHidden && $0.currentItem?.id == id }
        return (cards + rows).first?.accessibilityLabel()
    }

    private static func holdCommand(_ isHeld: Bool) async throws {
        guard let window = panel.window, let event = NSEvent.keyEvent(
            with: .flagsChanged, location: .zero, modifierFlags: isHeld ? .command : [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_Command)
        ) else { throw Failure(description: "the panel takes no keys") }
        NSApp.postEvent(event, atStart: false)
        try await settle(100)
    }

    /// Nothing is read from the database until the returned closure is called.
    private nonisolated static func holdReader(of manager: DeckSQLManager) async -> @Sendable () -> Void {
        let gate = DispatchSemaphore(value: 0)
        await withCheckedContinuation { entered in
            Task.detached {
                _ = await manager.withReadDBAsync { _, _ in
                    entered.resume()
                    gate.wait()
                }
            }
        }
        return { gate.signal() }
    }

    private static var pasted: String? { ClipboardService.shared.pasteboard.string(forType: .string) }
    private static func back(_ layout: LayoutMode) -> UInt16 { layout == .horizontal ? KeyCode.leftArrow : KeyCode.upArrow }
    private static func forward(_ layout: LayoutMode) -> UInt16 { layout == .horizontal ? KeyCode.rightArrow : KeyCode.downArrow }
    private static let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3].map(UInt16.init)

    // MARK: - Checks

    /// Three important clips that are older than everything else.
    private static func few(_ manager: DeckSQLManager, _ layout: LayoutMode, _ name: String) async throws {
        let ids = try await fill(["!address", "!mail", "!phone"] + (1...20).map { "copy \($0)" }, manager)
        let important = Array(ids[0..<3].reversed()), newest = ids[22]
        try await show(layout)
        expect(store.items.prefix(3).compactMap(\.id) == important, "\(name): the important clips are not in front")
        expect(viewModel.focusedHistoryItemID == newest, "\(name): the newest copy \(newest) is not selected, but \(viewModel.focusedHistoryItemID ?? 0) of \(store.items.compactMap(\.id)), opening \(store.listWindow.opening ?? -1)")
        let sight = inSight()
        expect(Set(important + [newest]).isSubset(of: sight), "\(name): of the important clips and the newest copy, \(sight.filter { (important + [newest]).contains($0) }.count) are in sight")
        for id in sight {
            let isSaid = label(of: id)?.contains(word) == true
            expect(isSaid == important.contains(id), "\(name): VoiceOver says “\(label(of: id) ?? "nothing")” for \(important.contains(id) ? "an important" : "another") clip")
        }

        try await holdCommand(true)
        let numbers = badges()
        expect(numbers[newest] == 1 && numbers[ids[21]] == 2 && important.allSatisfy { numbers[$0] == nil }, "\(name): the badges are \(numbers.values.sorted()), and the newest copy has \(numbers[newest] ?? 0)")
        try await holdCommand(false)

        try await press(back(layout), "")
        expect(viewModel.focusedHistoryItemID == important[2], "\(name): the arrow back does not reach the important clips")
        try await press(forward(layout), "")
        try await press(back(layout), "", .shift)
        try await press(back(layout), "", .shift)
        expect(viewModel.markedItemIDs == [newest, important[2], important[1]], "\(name): ⇧ with the arrow marks \(viewModel.markedItemIDs) across the border")
        try await press(KeyCode.escape, "\u{1B}")

        try await press(digits[1], "2", .command)
        expect(pasted == "copy 19", "\(name): ⌘2 pastes \(pasted ?? "nothing")")
        // What was pasted is the newest copy of the next opening.
        guard await MemOptBenchmark.wait(5, { !store.isPanelActive }) else { throw Failure(description: "\(name): ⌘2 does not close the panel") }
        try await show(layout)
        expect(viewModel.focusedHistoryItemID == ids[21], "\(name): the clip pasted last is not selected")
        try await press(KeyCode.return, "\r")
        expect(pasted == "copy 19", "\(name): Return pastes \(pasted ?? "nothing")")
    }

    private static func newestIsImportant(_ manager: DeckSQLManager, _ layout: LayoutMode, _ name: String) async throws {
        for count in [2, 120] {
            let ids = try await fill((1...12).map { "\(count)-\($0)" } + (1...count).map { "!kept \($0)" }, manager)
            try await show(layout)
            expect(viewModel.focusedHistoryItemID == ids.last, "\(name): with \(count) important clips the newest copy, an important one, is not selected")
            expect(ids.last.map(inSight().contains) == true, "\(name): with \(count) important clips the newest copy is not in sight")
            if store.items.allSatisfy(\.isImportant) {
                // The clip of ⌘1 has to be read first. Whoever selects something else meanwhile does not get it.
                let before = pasted
                do {
                    let release = await holdReader(of: manager)
                    defer { release() }
                    try await press(digits[0], "1", .command)
                    viewModel.markedItemIDs = [ids[ids.count - 2]]
                }
                try await settle(400)
                expect(pasted == before, "\(name): ⌘1 pastes \(pasted ?? "nothing") after something else was selected")
                viewModel.markedItemIDs = []
            }
            try await press(digits[0], "1", .command)
            guard await MemOptBenchmark.wait(5, { pasted == "\(count)-12" }) else {
                expect(false, "\(name): with \(count) important clips in front, ⌘1 pastes \(pasted ?? "nothing")")
                continue
            }
        }
    }

    private static func many(_ manager: DeckSQLManager, _ layout: LayoutMode, _ name: String) async throws {
        let ids = try await fill((1...180).map { "!kept \($0)" } + (1...60).map { "copy \($0)" }, manager)
        let important = Array(ids[0..<180].reversed())
        // Opened twice: once from nothing, once from what the panel kept.
        for round in ["cold", "warm"] {
            try await present(layout)
            guard await MemOptBenchmark.wait(10, { clip != nil && !inSight().isEmpty }) else { throw Failure(description: "\(name): no list") }
            let first = place(of: ids[239])
            for _ in 0..<70 {
                try await settle(10)
                let now = place(of: ids[239])
                guard let first, let now, abs(now.x - first.x) < 1, abs(now.y - first.y) < 1 else {
                    expect(false, "\(name), \(round): the newest copy moves from \(first ?? .zero) to \(now ?? .zero) after the panel opened")
                    break
                }
            }
            expect(viewModel.focusedHistoryItemID == ids.last, "\(name), \(round): behind 180 important clips, clip \(viewModel.focusedHistoryItemID ?? 0) is selected instead of the newest copy \(ids[239])")
            let sight = inSight()
            expect(sight.contains(ids[239]) && sight.contains(ids[238]), "\(name), \(round): behind 180 important clips, \(sight) are in sight and not the newest copies")
            if round == "cold" {
                panel.setPresented(false, animated: false)
                guard await MemOptBenchmark.wait(5, { !store.isPanelActive }) else { throw Failure(description: "the panel does not close") }
                try await settle(900)
                // The page that is read then has more clips in front than what the panel kept, as when the rows got smaller meanwhile.
                store.openingWindow?.narrow(to: 21)
            }
        }
        // Key by key through all important clips, which are not loaded yet.
        for step in 1...180 {
            try postKey(back(layout), "")
            let wanted = important[180 - step]
            guard await MemOptBenchmark.wait(3, { viewModel.focusedHistoryItemID == wanted }) else {
                expect(false, "\(name): the arrow back stops after \(step - 1) of 180 important clips, at clip \(viewModel.focusedHistoryItemID ?? 0) instead of \(wanted), with \(store.items.count) loaded")
                break
            }
            if step.isMultiple(of: 30) {
                try await settle(400)
                expect(inSight().contains(wanted), "\(name): after \(step) steps back the selected clip is not in sight")
            }
        }
        let shown = store.items.compactMap(\.id)
        expect(Set(shown).count == shown.count && shown.starts(with: important), "\(name): the way back shows clips twice or leaves some out")
        try await press(KeyCode.a, "a", .control)
        expect(viewModel.focusedHistoryItemID == ids.last && inSight().contains(ids[239]), "\(name): ⌃A does not go to the newest copy")
        try await swipeBack(layout, name, toward: important[0])

        // The selected clip goes in front of what is loaded. Its neighbour takes the selection, and the list stays there.
        try await press(KeyCode.a, "a", .control)
        try await press(forward(layout), "")
        try await settle(300)
        let place = clip?.bounds.origin
        store.updateItemTag(itemId: ids[238], tagId: DeckTag.importantTagId)
        guard await MemOptBenchmark.wait(3, { !store.items.contains { $0.id == ids[238] } }) else { throw Failure(description: "\(name): marking leaves the clip in its place") }
        try await settle(500)
        expect(viewModel.focusedHistoryItemID == ids[237] && clip?.bounds.origin == place,
               "\(name): marking the selected clip selects \(viewModel.focusedHistoryItemID ?? 0) and moves the list from \(place ?? .zero) to \(clip?.bounds.origin ?? .zero)")
    }

    private static func swipeBack(_ layout: LayoutMode, _ name: String, toward first: Int64) async throws {
        guard let window = panel.window, let scrollView = clip?.enclosingScrollView else { throw Failure(description: "\(name): no list") }
        let gesture = PanelLoadGesture(
            window: window.windowNumber, location: scrollView.convert(CGPoint(x: scrollView.bounds.midX, y: scrollView.bounds.midY), to: nil),
            axis: layout == .vertical ? .y : .x, pointsPerEvent: 110, forwardShare: 0, scrollView: scrollView
        )
        let selected = viewModel.focusedHistoryItemID
        for _ in 0..<12 where !inSight().contains(first) { _ = await gesture.run(seconds: 1) }
        expect(inSight().first == first, "\(name): swiping back does not reach the first important clip")
        expect(viewModel.focusedHistoryItemID == selected, "\(name): swiping back moves the selection")
        let shown = store.items.compactMap(\.id)
        expect(Set(shown).count == shown.count, "\(name): swiping back shows a clip twice")
    }

    /// Marking and unmarking, one and several, by menu and by dragging, with the motion that deleting has.
    private static func marking(_ manager: DeckSQLManager) async throws {
        let ids = try await fill(["!address"] + (1...20).map { "copy \($0)" }, manager)
        let newest = ids[20], chosen = ids[17]
        try await show(.horizontal)
        for (tag, wanted) in [(DeckTag.importantTagId, [chosen, ids[0], newest]), (-1, [ids[0], newest, ids[19], ids[18], chosen])] {
            let offset = clip?.bounds.origin
            store.updateItemTag(itemId: chosen, tagId: tag)
            guard await MemOptBenchmark.wait(2, { store.items.prefix(wanted.count).compactMap(\.id) == wanted }) else {
                expect(false, "tag \(tag) leaves the clip in its place")
                continue
            }
            let isSliding = await MemOptBenchmark.wait(1) {
                clip.map { views(of: HorizontalHistoryCardView.self, in: $0).filter { !$0.isHidden && HistoryEditAnimation.isTransitioning($0) }.count > 1 } == true
            }
            expect(isSliding != NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "cards slide after the tag \(tag): \(isSliding), which Reduce Motion does not say")
            try await settle(600)
            let sight = inSight()
            expect(sight.count > 2 && store.items.compactMap(\.id).starts(with: sight), "after the tag \(tag) the cards are \(sight), in another order than the list")
            expect(viewModel.focusedHistoryItemID == newest && clip?.bounds.origin == offset,
                   "the tag \(tag) of another clip moves the selection to \(viewModel.focusedHistoryItemID ?? 0) instead of \(newest), or the list from \(offset ?? .zero) to \(clip?.bounds.origin ?? .zero)")
        }

        // Three selected clips, marked at once.
        let several = [ids[12], ids[15], ids[9]]
        viewModel.markedItemIDs = several
        let menu = ClipItemMenu.entries(for: .init(
            item: try clipItem(ids[15]), isMultiSelected: true, onStartTitleEditing: {}, onTogglePreview: {}, onDelete: {}
        ))
        guard let entry = menu.first(where: { $0.title == ClipItemContextMenuText.markImportant }) else { throw Failure(description: "the menu cannot mark several clips") }
        entry.action()
        let wanted = [ids[15], ids[12], ids[9], ids[0], newest]
        expect(await MemOptBenchmark.wait(3) { store.items.prefix(5).compactMap(\.id) == wanted }, "three clips marked at once are not in front")
        expect(viewModel.markedItemIDs == several, "marking several clips ends their selection")
        try await press(KeyCode.escape, "\u{1B}")
    }

    /// The mark is there in every view and every state of a card or row, and touches nothing else on it.
    private static func marks(_ manager: DeckSQLManager) async throws {
        let ids = try await fill(["!address", "!named"] + (1...3).map { "copy \($0)" }, manager)
        await manager.updateCustomTitle(id: ids[1], customTitle: "A name that is much longer than the card or the row is wide, so that it is cut off at the end")
        for (layout, isCompact) in [(LayoutMode.horizontal, false), (.vertical, false), (.vertical, true)] {
            let name = layout == .horizontal ? "card" : isCompact ? "compact row" : "row"
            viewModel.usesCompactRows = isCompact
            try await show(layout)
            for state in ["at rest", "with its number", "selected", "in the queue"] {
                if state == "with its number" { try await select(tag: "text") ; try await holdCommand(true) }
                if state == "selected" { viewModel.markedItemIDs = [ids[0], ids[1]] }
                if state == "in the queue" { PasteQueueService.shared.toggleQueueMode(); PasteQueueService.shared.addToQueue(try clipItem(ids[0])) }
                try await settle(300)
                for id in ids[0...2] {
                    try checkMark(of: id, isThere: id != ids[2], "\(name) \(state)")
                }
                if state == "with its number" { try await holdCommand(false); try await select(tag: nil) }
                viewModel.markedItemIDs = []
            }
            PasteQueueService.shared.toggleQueueMode()
            // In a view that keeps its order, the mark comes and goes where the clip stands.
            try await select(tag: "text")
            let order = store.items.compactMap(\.id)
            for tag in [DeckTag.importantTagId, -1] {
                store.updateItemTag(itemId: ids[4], tagId: tag)
                try await settle(300)
                try checkMark(of: ids[4], isThere: tag != -1, "\(name) after the tag \(tag) among the texts")
                expect(store.items.compactMap(\.id) == order, "\(name): the tag \(tag) changes the order of the texts")
            }
            // Also on a card that came into sight by scrolling.
            let more = try await store((1...60).map { "more \($0)" }, manager)
            try await select(tag: nil)
            try await select(tag: "text")
            while store.hasMoreData {
                store.loadNextPage()
                await store.paginationTask?.value
            }
            try await settle(300)
            guard let clip, let list = clip.enclosingScrollView else { throw Failure(description: "no list") }
            let middle = CGFloat(store.items.count / 2) / CGFloat(store.items.count)
            clip.setBoundsOrigin(layout == .horizontal ? NSPoint(x: clip.documentRect.width * middle, y: 0) : NSPoint(x: 0, y: clip.documentRect.height * middle))
            list.reflectScrolledClipView(clip)
            try await settle(300)
            guard let scrolled = inSight().dropFirst().first, more.contains(scrolled) else { throw Failure(description: "the list does not scroll") }
            store.updateItemTag(itemId: scrolled, tagId: DeckTag.importantTagId)
            try await settle(300)
            try checkMark(of: scrolled, isThere: true, "\(name) that was scrolled to")
            for id in more { await store.deleteItemById(id: id) }
            try await select(tag: nil)
            panel.setPresented(false, animated: false)
            guard await MemOptBenchmark.wait(5, { !store.isPanelActive }) else { throw Failure(description: "the panel does not close") }
        }
        viewModel.usesCompactRows = false
    }

    /// Every kind of clip with its mark: of a few important ones and of many, with numbers, selected, queued and with a title.
    private static func pictures(_ manager: DeckSQLManager, _ folder: URL) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = try picture(saying: "Invoice 4711")
        for (count, name) in [(1, "few"), (30, "many")] {
            _ = try await fill([], manager)
            for round in 0..<count {
                let texts = ["!12 Main Street, Springfield \(round)", "!hello@example.com \(round)", "!https://example.com/\(round)"]
                _ = try await store(Array(texts.prefix(count == 1 ? 3 : 2)), manager)
            }
            _ = try await store(["func greet() {\n    print(\"Hello\")\n}", "Lunch on Friday at one?", "https://apple.com", "The number of the order is 4711", "See you tomorrow"], manager)
            clock += 1
            let shot = ClipboardItem(pasteboardType: .png, data: image, previewData: nil, timestamp: clock, appPath: "/System/Applications/Preview.app",
                                     appName: "Preview", searchText: "", contentLength: image.count, tagId: count == 1 ? DeckTag.importantTagId : -1)
            _ = await manager.insert(item: shot, scheduleSemanticEmbedding: false)
            _ = try await store(["A new copy"], manager)
            await manager.updateCustomTitle(id: try await store(["!named"], manager)[0], customTitle: "The address of the office in Springfield")
            _ = try await store(["The newest copy"], manager)
            for look in [AIChatWindowCheck.Backdrop.light, .dark] {
                NSApp.appearance = NSAppearance(named: look.appearance)
                for (layout, isCompact) in [(LayoutMode.horizontal, false), (.vertical, false), (.vertical, true)] {
                    viewModel.usesCompactRows = isCompact
                    try await show(layout)
                    let view = "\(name)-\(layout == .horizontal ? "horizontal" : isCompact ? "compact" : "vertical")-\(look == .dark ? "dark" : "light")"
                    func take(_ state: String) async throws {
                        guard let window = panel.window else { return }
                        try await AIChatWindowCheck.picture(of: window, over: look, to: folder.appendingPathComponent("\(view)\(state).png"))
                    }
                    try await take("")
                    if count == 1 {
                        try await holdCommand(true)
                        try await take("-numbers")
                        try await holdCommand(false)
                        viewModel.markedItemIDs = store.items.prefix(3).compactMap(\.id)
                        try await settle(300)
                        try await take("-selected")
                        viewModel.markedItemIDs = []
                        PasteQueueService.shared.toggleQueueMode()
                        store.items.prefix(4).forEach { PasteQueueService.shared.addToQueue($0) }
                        try await settle(300)
                        try await take("-queue")
                        PasteQueueService.shared.toggleQueueMode()
                    }
                    panel.setPresented(false, animated: false)
                    guard await MemOptBenchmark.wait(5, { !store.isPanelActive }) else { throw Failure(description: "the panel does not close") }
                    try await settle(900)
                }
            }
        }
    }

    /// Chooses the chip of a kind, or all clips.
    private static func select(tag kind: String?) async throws {
        guard let tag = viewModel.tags.first(where: { kind == nil ? $0.id == 1 : $0.typeFilter?.contains(kind ?? "") == true }) else { throw Failure(description: "no chip for \(kind ?? "all")") }
        viewModel.selectTag(tag)
        guard await MemOptBenchmark.wait(5, { !viewModel.hasPendingSearch && !store.isLoading }) else { throw Failure(description: "the chip \(tag.name) shows nothing") }
        try await settle(300)
    }

    private static func checkMark(of id: Int64, isThere: Bool, _ state: String) throws {
        guard let clip else { throw Failure(description: "\(state): no list") }
        var mark: CGRect?, others: [String: CGRect] = [:]
        if let card = views(of: HorizontalHistoryCardView.self, in: clip).first(where: { !$0.isHidden && $0.item?.id == id }) {
            mark = card.markIconLayer.isHidden || card.markIconLayer.contents == nil ? nil : card.markIconLayer.convert(card.markIconLayer.bounds, to: card.layer)
            for (name, layer) in [("app icon", card.appIconLayer), ("kind", card.typeIconLayer), ("badge", card.badgeSurfaceLayer)] where !layer.isHidden {
                others[name] = layer.convert(layer.bounds, to: card.layer)
            }
            others["edge"] = CGRect(x: card.cardRect.maxX - Const.space8, y: 0, width: 100, height: 100)
        } else if let row = views(of: VerticalHistoryRowView.self, in: clip).first(where: { !$0.isHidden && $0.currentItem?.id == id }) {
            mark = row.pinLayer.isHidden ? nil : row.pinLayer.frame
            let trailing: CGFloat = row.isCompact ? 56 : Const.verticalRowTrailingWidth
            let end = row.bounds.width - (row.isCompact ? Const.space8 : Const.space12)
            if row.isCompact {
                others["date or badge"] = CGRect(x: end - trailing, y: 0, width: trailing, height: row.bounds.height)
            } else {
                others["date"] = CGRect(x: end - trailing, y: 0, width: trailing, height: 18 + 14)
                others["kind or badge"] = CGRect(x: end - (row.badge?.size.width ?? 14), y: 0, width: trailing, height: row.bounds.height)
            }
            others["title"] = CGRect(origin: row.textSurfaceLayer.frame.origin, size: CGSize(width: end - trailing - Const.space8 - row.pinWidth - row.textSurfaceLayer.frame.minX, height: row.bounds.height))
        } else {
            return expect(false, "\(state): no view for the clip \(id)")
        }
        expect((mark != nil) == isThere, "\(state): the mark of the clip \(id) is \(mark == nil ? "missing" : "there")")
        for (name, frame) in others where mark?.intersects(frame) == true { expect(false, "\(state): the mark \(mark ?? .zero) touches the \(name) \(frame)") }
    }

    private static func clipItem(_ id: Int64) throws -> ClipboardItem {
        guard let item = store.items.first(where: { $0.id == id }) else { throw Failure(description: "clip \(id) is not loaded") }
        return item
    }

    private static func copy(_ text: String) async -> Int64 {
        let item = ClipboardItem(pasteboardType: .string, data: Data(text.utf8), previewData: nil, timestamp: Int64(Date().timeIntervalSince1970),
                                 appPath: "", appName: "Notes", searchText: text, contentLength: text.utf16.count)
        return await withCheckedContinuation { saved in
            store.insertItem(item, completion: { saved.resume(returning: $0.id ?? 0) }, shouldScheduleSemanticEmbedding: false)
        }
    }

    private static func pinned(_ manager: DeckSQLManager) async throws {
        let ids = try await fill(["!address", "!mail"] + (1...20).map { "copy \($0)" }, manager)
        try await show(.horizontal)
        let first = await copy("made while the panel is open")
        try await settle(600)
        expect(viewModel.focusedHistoryItemID == first && inSight().contains(first), "a new copy is not selected in an open panel")
        expect(store.items.prefix(3).compactMap(\.id) == [ids[1], ids[0], first], "a new copy is not behind the important clips")

        try await press(UInt16(kVK_ANSI_P), "π", .option)
        try await press(KeyCode.rightArrow, "")
        try await press(KeyCode.rightArrow, "")
        let selected = viewModel.focusedHistoryItemID
        let second = await copy("made while the panel is pinned")
        try await settle(600)
        expect(viewModel.focusedHistoryItemID == selected, "a new copy moves the selection of a pinned panel")
        expect(store.items.prefix(4).compactMap(\.id) == [ids[1], ids[0], second, first], "a new copy is in the wrong place of a pinned panel")
        let order = store.items.compactMap(\.id)
        viewModel.pasteItem(try clipItem(ids[0]))
        try await settle(600)
        expect(store.items.compactMap(\.id) == order, "pasting from a pinned panel moves its clips")
        store.updateItemTag(itemId: ids[15], tagId: DeckTag.importantTagId)
        expect(await MemOptBenchmark.wait(2) { Set(store.items.prefix(3).compactMap(\.id)) == [ids[15], ids[1], ids[0]] }, "marking does not move the clip in a pinned panel")
        try await press(UInt16(kVK_ANSI_P), "π", .option)
    }

    /// The order by the app in front is for the history alone.
    private static func ranking(_ manager: DeckSQLManager) async throws {
        // Whichever app the person brings to the front meanwhile, it prefers links.
        guard await MemOptBenchmark.wait(10, { NSWorkspace.shared.frontmostApplication != nil }) else { throw Failure(description: "no app is in front") }
        let context = ContextAwareService.shared, before = context.getUserOverrides()
        let apps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        for app in apps { context.setUserOverride(bundleId: app, types: ["url"]) }
        DeckUserDefaults.contextAwareEnabled = true
        defer {
            DeckUserDefaults.contextAwareEnabled = false
            for app in apps {
                if let types = before[app] { context.setUserOverride(bundleId: app, types: types) } else { context.removeUserOverride(bundleId: app) }
            }
        }
        let ids = try await fill(["!address", "!mail"] + (1...10).map { "copy \($0)" } + ["https://example.com/wanted"] + (11...20).map { "copy \($0)" }, manager)
        try await show(.horizontal)
        let cards = clip.map { views(of: HorizontalHistoryCardView.self, in: $0).filter { !$0.isHidden }.sorted { $0.frame.minX < $1.frame.minX }.compactMap(\.item?.id) } ?? []
        expect(cards.starts(with: [ids[1], ids[0]]), "with an order by app the important clips are not in front")
        expect(cards.count > 2 && cards[2] == ids[12] && viewModel.focusedHistoryItemID == ids[12], "with an order by app the first clip of the history, a link, is not selected")
    }

    private static func queue(_ manager: DeckSQLManager) async throws {
        let ids = try await fill(["!address", "!mail"] + (1...20).map { "copy \($0)" }, manager)
        try await show(.horizontal)
        let queue = PasteQueueService.shared
        try await press(UInt16(kVK_ANSI_Q), "œ", .option)
        guard queue.isQueueMode else { throw Failure(description: "⌥Q does not start the queue") }
        for digit in 0..<2 { try await press(digits[digit], "\(digit + 1)", .command) }
        expect(queue.queue.compactMap(\.id) == [ids[21], ids[20]], "⌘1 and ⌘2 put \(queue.queue.map(\.searchText)) into the queue")
        queue.toggleQueueMode()
    }
}
#endif
