// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Panel check for isolated debug runs (DECK_MEMOPT_SCENARIO=panel).
// Selects several items with clicks and keys, pastes, copies, edits and deletes them, recognizes the text of
// an image that was stored without it, and pins the panel. With DECK_MEMOPT_OUTPUT set to a folder it also
// writes pictures there. The panel stays behind the desktop and never takes the keyboard.

import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor
enum PanelCheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static let store = DeckDataStore.shared
    static let viewModel = DeckViewModel.shared
    static let panel = MainWindowController.shared
    private static var pasteboard: NSPasteboard { ClipboardService.shared.pasteboard }
    private static var problems: [String] = []
    static var itemCount = 13
    private static var backdrop = AIChatWindowCheck.Backdrop.light

    static func run(manager: DeckSQLManager, output: String) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["DECK_MEMOPT_PASTEBOARD"] != nil, environment["CFFIXED_USER_HOME"] != nil else {
            throw Failure(description: "set DECK_MEMOPT_PASTEBOARD to a name and CFFIXED_USER_HOME to an empty folder; the panel writes to the clipboard")
        }
        // CFFIXED_USER_HOME does not move preferences: they are the Mac's own Deck preferences, so they go back as they were.
        let domain = Bundle.main.bundleIdentifier ?? ""
        let savedPreferences = UserDefaults.standard.persistentDomain(forName: domain)
        defer {
            UserDefaults.standard.setPersistentDomain(savedPreferences ?? [:], forName: domain)
            CFPreferencesAppSynchronize(domain as CFString)
        }
        NSApp.setActivationPolicy(.accessory)
        guard DeckUserDefaults.storage !== UserDefaults.standard else {
            throw Failure(description: "isolated panel check must not write to live UserDefaults.standard")
        }
        // Without direct pasting the panel writes to the clipboard and leaves the keys of other apps alone.
        DeckUserDefaults.pasteDirectly = false
        DeckUserDefaults.contextAwareEnabled = false
        let run = environment["DECK_MEMOPT_RUN"]
        let important = run.flatMap { $0.hasPrefix("important-first") ? $0.dropFirst("important-first".count) : nil }
        if run == "history-edits" || run == "shortcuts" || run == "undo" || run == "history-motion" || important != nil {
            MainWindowController.isStaged = true
            guard let window = panel.window, !window.canBecomeKey, !window.canBecomeMain else {
                throw Failure(description: "a staged history panel could take keyboard focus")
            }
            if run == "history-edits" {
                try await historyEdits(manager)
                return try finish()
            }
            panel.viewController.reduceMotionOverride = false
            if run == "shortcuts" {
                try await rapidToggles()
                try await reopening()
            }
            if let important {
                try await importantFirst(manager, part: important, output.isEmpty ? nil : URL(fileURLWithPath: output, isDirectory: true))
                return try finish()
            }
            _ = try await fill(manager)
            if run == "shortcuts" { try await slide() }
            if run == "history-motion" {
                try await filmHistoryEdits(output)
                return try finish()
            }
            try await undoDeletion(manager)
            return try finish()
        }
        let folder = output.isEmpty ? nil : URL(fileURLWithPath: output, isDirectory: true)
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

        if environment["DECK_MEMOPT_RUN"] == "soak" {
            try await soak(manager)
            return try finish()
        }
        if environment["DECK_MEMOPT_RUN"]?.hasSuffix("dark") == true { backdrop = .dark }
        NSApp.appearance = NSAppearance(named: backdrop.appearance)
        try checkAdaptiveBackdrop()
        let image = try await fill(manager)
        if environment["DECK_MEMOPT_RUN"]?.hasPrefix("dragging") == true {
            try await dragging(manager, folder)
            return try finish()
        }
        if environment["DECK_MEMOPT_RUN"]?.hasPrefix("vertical") == true {
            try await verticalBars()
            return try finish()
        }
        try await recognition(of: image, manager)
        if environment["DECK_MEMOPT_RUN"]?.hasPrefix("image-text") == true {
            try await recognizeLanguages()
            try await imageText(manager, folder)
            return try finish()
        }
        try await open(.horizontal, animated: true)
        try checkHistoryActions()
        try await oneFocus()
        try await tooltipFollows()
        try await previewStandsWithPanel()
        try await longTexts()
        try await recognizeLanguages()
        try await severalItems(folder)
        try await imageText(manager, folder)
        try await pinning(folder)
        try await editing(manager)
        try await rows(folder)
        viewModel.markedItemIDs = []
        try await verticalBars()
        try await dragging(manager, folder)
        try finish()
    }

    private static func finish() throws {
        for problem in problems { print("PANEL_PROBLEM \(problem)") }
        guard problems.isEmpty else { throw Failure(description: "\(problems.count) problems") }
    }

    static func expect(_ condition: Bool, _ problem: String) {
        if !condition { problems.append(problem) }
    }

    static func settle(_ milliseconds: Int = 350) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
    }

    // MARK: - Focus and tooltips

    /// The insertion point and the selected card never show at the same time.
    private static func oneFocus() async throws {
        guard let window = panel.window else { throw Failure(description: "no panel") }
        func isWriting() -> Bool { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
        for round in 1...2 {
            viewModel.focusArea = .search
            viewModel.refreshSearchFocus()
            try await settle()
            expect(isWriting() && !viewModel.areCardsFocused, "round \(round): the search field has no insertion point, or a card looks selected beside it")
            viewModel.focusArea = .history
            try await settle()
            expect(!isWriting() && viewModel.areCardsFocused, "round \(round): the insertion point stays in the search field")
        }
    }

    /// A tooltip stays centered on a control that changes its width.
    private static func tooltipFollows() async throws {
        guard let window = panel.window, let content = window.contentView else { throw Failure(description: "no panel") }
        let anchor = DeckTooltipAnchorView.AnchorView(frame: NSRect(x: 200, y: 120, width: 28, height: 28))
        content.addSubview(anchor)
        let owner = UUID()
        defer {
            DeckPanelTooltipController.hideIfInitialized(ownerID: owner)
            anchor.removeFromSuperview()
        }
        let show = { DeckPanelTooltipController.shared.show(text: "Resume", placement: .top, ownerID: owner, relativeTo: anchor) }
        show()
        anchor.onMove = show
        for width in [90, 28] as [CGFloat] {
            anchor.frame = NSRect(x: 228 - width, y: 120, width: width, height: 28)
            let middle = window.convertToScreen(anchor.convert(anchor.bounds, to: nil)).midX
            let tooltip = DeckPanelTooltipController.shared.debugFrame?.midX ?? 0
            expect(abs(tooltip - middle) < 1, "the tooltip is \(Int(tooltip - middle)) points beside its control")
        }
    }

    // MARK: - History

    private static let apps = [("/System/Applications/Notes.app", "Notes"), ("/System/Applications/Mail.app", "Mail"), ("/System/Applications/Calendar.app", "Calendar")]

    /// The newest first: an image, then "Item 1" to "Item 12".
    private static func fill(_ manager: DeckSQLManager) async throws -> Int64 {
        let now = Int64(Date().timeIntervalSince1970)
        for index in (1...12).reversed() {
            let app = apps[index % apps.count]
            let text = "Item \(index): " + ["the address of the office", "a link to the notes", "the number of the order"][index % 3]
            let item = ClipboardItem(
                pasteboardType: .string, data: Data(text.utf8), previewData: nil, timestamp: now - Int64(index) * 700,
                appPath: app.0, appName: app.1, searchText: text, contentLength: text.count
            )
            guard await manager.insert(item: item, scheduleSemanticEmbedding: false) > 0 else { throw Failure(description: "could not store an item") }
        }
        let data = try picture(saying: "Invoice 4711\nDue on Friday")
        let image = ClipboardItem(
            pasteboardType: .png, data: data, previewData: nil, timestamp: now, appPath: apps[0].0, appName: apps[0].1,
            searchText: "", contentLength: data.count
        )
        // As an import does, without recognizing the text.
        return await manager.insert(item: image, scheduleSemanticEmbedding: false)
    }

    static func picture(saying text: String) throws -> Data {
        let size = NSSize(width: 900, height: 420)
        let image = NSImage(size: size, flipped: false) { bounds in
            NSColor.white.setFill()
            bounds.fill()
            NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 92, weight: .medium), .foregroundColor: NSColor.black])
                .draw(in: bounds.insetBy(dx: 60, dy: 60))
            return true
        }
        guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw Failure(description: "could not draw the image")
        }
        return png
    }

    private static func recognition(of id: Int64, _ manager: DeckSQLManager) async throws {
        // Once an image without text, then one whose text was read wrong before.
        for (known, readsAgain, isRead) in [("", false, true), ("Iltt deck", false, false), ("Iltt deck", true, true)] {
            guard await manager.updateSearchText(id: id, searchText: known) else { throw Failure(description: "could not set the text of the image") }
            OCRBacklog.shared.start(readingAgain: readsAgain)
            guard await MemOptBenchmark.wait(240, { !OCRBacklog.shared.isRunning }) else { throw Failure(description: "recognition does not end") }
            expect(DeckUserDefaults.ocrBacklogNextID == 0, "recognition would start again with the next launch")
            try await settle()
            let text = manager.fetchSearchText(for: id) ?? "nothing"
            expect(isRead ? text.contains("4711") : text == known, "an image with the text “\(known)” has “\(text)” after reading images, again: \(readsAgain)")
        }
    }

    // MARK: - Panel

    private static func checkAdaptiveBackdrop() throws {
        guard #available(macOS 26.0, *), PanelBackdropLuminanceMonitor.isSupported else { return }
        let controller = MainViewController()
        let root = controller.view
        root.frame.size = NSSize(width: 440, height: 240)
        controller.updatePanelContentInsets(NSEdgeInsets(top: 6, left: 8, bottom: 10, right: 12))
        guard let host = root.subviews.flatMap(\.subviews).compactMap({ $0 as? PanelGeometryHostView }).first,
              let layer = host.layer else { throw Failure(description: "missing panel surface") }
        let cards = NSView(frame: host.bounds)
        defer { controller.releasePanelContentForMemory() }
        var readings = [Double]()
        controller.startBackdropLuminanceMonitoring { readings.append($0) }
        host.installContentView(cards)
        guard let glass = host.subviews.flatMap(\.subviews).compactMap({ $0 as? NSGlassEffectView }).first else {
            throw Failure(description: "missing glass surface")
        }
        expect(glass.style == .regular && glass.contentView === cards && cards.alphaValue == 1, "empty glass before the first reading")
        guard let probe = layer.sublayers?.first, probe.delegate === controller.backdropLuminanceMonitor else {
            throw Failure(description: "the luminance probe escapes the rounded surface")
        }
        expect(layer.masksToBounds && layer.cornerRadius > 0 && probe.frame == layer.bounds, "unclipped panel corners")
        root.frame.size.width -= 60
        root.layoutSubtreeIfNeeded()
        layer.layoutIfNeeded()
        expect(probe.frame == layer.bounds, "the luminance probe did not follow the panel resize")
        controller.stopBackdropLuminanceMonitoring()
        expect(cards.alphaValue == 1 && probe.superlayer == nil, "quick close hid cards or left the probe active")
        controller.startBackdropLuminanceMonitoring { readings.append($0) }
        expect(glass.style == .regular && cards.alphaValue == 1, "a warm reopen replaced the panel with clear glass")
        controller.backdropLuminanceMonitor.backdropLayer(probe, didChangeLuma: 0.1)
        guard let next = layer.sublayers?.first else { throw Failure(description: "no new probe") }
        controller.backdropLuminanceMonitor.backdropLayer(next, didChangeLuma: 0.9)
        expect(readings == [0.9], "an old callback chose the new appearance")
        expect(glass.style == .regular && cards.alphaValue == 1, "a reading changed the glass style or hid cards")
        controller.stopBackdropLuminanceMonitoring()
    }

    static func open(_ layout: LayoutMode, animated: Bool = false) async throws {
        if panel.window?.isVisible == true {
            panel.setPresented(false, animated: false)
            try await settle(900)
        }
        viewModel.layoutMode = layout
        panel.applyWindowLevelPreference()
        panel.setPresented(true, animated: animated)
        if animated && store.isPreparingInitialPresentation {
            expect(store.preparedCommitWhenReady, "cold panel defers its first page until after the slide")
        }
        guard await MemOptBenchmark.wait(10, { store.items.count == itemCount && !store.isPreparingInitialPresentation }) else {
            throw Failure(description: "the panel shows \(store.items.count) of \(itemCount) items; \(problems)")
        }
        try await settle(1_200)
    }

    static func item(_ index: Int) throws -> ClipboardItem {
        guard let item = store.items.first(where: { $0.searchText.hasPrefix("Item \(index):") }) else { throw Failure(description: "item \(index) is missing") }
        return item
    }

    static func press(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) async throws {
        try postKey(code, characters, modifiers)
        try await settle()
    }

    static func postKey(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) throws {
        guard let window = panel.window, let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: code
        ) else { throw Failure(description: "the panel takes no keys") }
        NSApp.postEvent(event, atStart: false)
    }

    static func textView(in view: NSView?) -> NSTextView? {
        (view as? NSTextView) ?? view?.subviews.lazy.compactMap { textView(in: $0) }.first
    }

    private static func list(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let list = view as? NSScrollView, list.frame.height >= viewModel.horizontalCardSize { return list }
        return view.subviews.lazy.compactMap { self.list(in: $0) }.first
    }

    /// Clicks the card at a place in the horizontal list, 0 is the first.
    private static func click(_ position: Int, _ modifiers: NSEvent.ModifierFlags = []) async throws {
        guard let window = panel.window, await MemOptBenchmark.wait(5, { list(in: window.contentView) != nil }),
              let list = list(in: window.contentView) else {
            throw Failure(description: "the panel has no list")
        }
        // The list moves to the card that was clicked before.
        var offset = CGFloat.infinity
        while offset != list.contentView.bounds.minX {
            offset = list.contentView.bounds.minX
            try await settle(400)
        }
        let width = viewModel.horizontalCardSize + Const.cardSpace
        let left = Const.cardSpace + width * CGFloat(position)
        // Bring the card into view, as the pointer can only reach what is on the screen.
        if left < offset || left + width > offset + list.contentView.bounds.width {
            list.contentView.scroll(to: NSPoint(x: max(0, left - width), y: list.contentView.bounds.minY))
            list.reflectScrolledClipView(list.contentView)
            try await settle()
        }
        let place = list.contentView.convert(NSPoint(x: left + width / 2, y: list.contentView.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: place, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
        try await settle(600)
    }

    static func picture(_ name: String, of window: NSWindow? = nil, _ folder: URL?) async throws {
        guard let folder, let window = window ?? panel.window else { return }
        try await AIChatWindowCheck.picture(of: window, over: backdrop, to: folder.appendingPathComponent("\(name).png"))
    }

    // MARK: - Checks

    private static func ids(_ numbers: [Int]) throws -> [Int64] {
        try numbers.compactMap { try item($0).id }
    }

    private static func position(_ number: Int) throws -> Int {
        let wanted = try item(number)
        return store.items.firstIndex(of: wanted) ?? 0
    }

    /// Recycled AppKit rows and cards must expose the same selection and action as a click.
    private static func checkHistoryActions() throws {
        let clip = try item(1)
        let frame = NSRect(x: 0, y: 0, width: 220, height: 220)
        let row = VerticalHistoryRowView(frame: frame)
        let card = HorizontalHistoryCardView(frame: frame)
        var taps = 0
        let tap: (ClipboardItem) -> Void = { if $0 === clip { taps += 1 } }
        row.onTap = tap
        row.configure(item: clip, isCompact: false, isSelected: true, quickPasteNumber: nil,
                      selectionNumber: 1, queuePosition: nil, allowAsyncLoad: false)
        card.configure(item: clip, cardSize: frame.width, trailingSpacing: 0, isSelected: true, quickPasteNumber: nil,
                       queuePosition: nil, selectionNumber: 1,
                       isPreviewActive: false, dwellGeneration: 0, backingScale: 2, onTap: tap, onTogglePreview: { _ in }, onDelete: { _ in })
        let views: [NSView] = [row, card]
        for view in views {
            expect(view.isAccessibilityElement() && view.isAccessibilitySelected() && view.accessibilityLabel()?.contains("Item 1") == true,
                   "inaccessible selected item in \(type(of: view))")
            expect(view.accessibilityPerformPress(), "cannot press \(type(of: view))")
        }
        row.retireToPool()
        card.retireToPool()
        for view in views {
            expect(!view.isAccessibilityElement() && !view.accessibilityPerformPress(), "retired \(type(of: view)) is still actionable")
        }
        expect(taps == 2, "expected two accessibility actions, got \(taps)")
    }

    private static func severalItems(_ folder: URL?) async throws {
        // The panel selects the first item by itself; a ⌘-click starts with the item clicked.
        try await click(try position(3), .command)
        try await click(try position(1), .command)
        expect(viewModel.markedItemIDs == (try ids([3, 1])), "⌘-clicks after opening select \(viewModel.markedItemIDs)")
        try await picture("several", folder)

        try await press(KeyCode.c, "c", .command)
        let copied = pasteboard.string(forType: .string)
        expect(copied == "\(try item(3).searchText)\n\(try item(1).searchText)", "⌘C copies \(copied ?? "nothing")")

        try await open(.horizontal)
        try await click(1)
        try await click(4, .shift)
        expect(viewModel.markedItemIDs.count == 4, "a ⇧-click selects \(viewModel.markedItemIDs.count) items")
        try await press(KeyCode.leftArrow, "\u{F702}", .shift)
        expect(viewModel.markedItemIDs == store.items[1...3].compactMap(\.id), "⇧← leaves \(viewModel.markedItemIDs)")
        try await press(KeyCode.escape, "\u{1B}")
        expect(viewModel.markedItemIDs.isEmpty && panel.window?.isVisible == true, "Esc does not only end the selection")

        // ⇧ extends from the last ⌘-click and keeps the items chosen before.
        try await click(1)
        try await click(4, .command)
        try await click(6, .shift)
        expect(viewModel.markedItemIDs == store.items[1...1].compactMap(\.id) + store.items[4...6].compactMap(\.id),
               "⌘-click, then ⇧-click select \(viewModel.markedItemIDs)")

        // A copy made elsewhere appears without moving the list or the selection.
        let marked = viewModel.markedItemIDs, selected = store.items[6].id
        let fresh = ClipboardItem(pasteboardType: .string, data: Data("Fresh".utf8), previewData: nil, timestamp: Int64(Date().timeIntervalSince1970),
                                  appPath: apps[0].0, appName: apps[0].1, searchText: "Fresh", contentLength: 5)
        store.insertItem(fresh)
        try await settle(1_000)
        itemCount += 1
        expect(store.items.first?.searchText == "Fresh" && viewModel.markedItemIDs == marked, "a new copy changes the selection to \(viewModel.markedItemIDs)")
        try await press(KeyCode.a, "a", .command)
        expect(viewModel.markedItemIDs.count == store.items.count, "⌘A selects \(viewModel.markedItemIDs.count) of \(store.items.count)")
        try await press(KeyCode.escape, "\u{1B}")
        _ = selected

        // With the image, its file comes along.
        try await click(store.items.firstIndex { $0.itemType == .image } ?? 0)
        try await click(store.items.firstIndex(of: try item(1)) ?? 0, .command)
        try await press(KeyCode.return, "\r")
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        expect(files.count == 1 && files.first?.pathExtension == "png", "an image and a text paste the files \(files)")
        expect(pasteboard.string(forType: .string)?.contains("Item 1") == true, "an image and a text paste \(pasteboard.string(forType: .string) ?? "no text")")
        expect(viewModel.markedItemIDs.isEmpty, "the selection stays after pasting")
    }

    /// What opens from the preview, such as its context menu, stands at the preview's level. That level has to be the
    /// panel's, whatever it changes to, or the panel covers the menu.
    private static func previewStandsWithPanel() async throws {
        guard let window = panel.window else { throw Failure(description: "no panel window") }
        MainWindowController.shared.preview.show(item: try item(1), relativeTo: window)
        defer { MainWindowController.shared.preview.hide() }
        try await settle(300)
        guard let preview = NSApp.windows.first(where: { $0 !== window && $0.isVisible && $0.styleMask.contains(.nonactivatingPanel) }) else {
            throw Failure(description: "no preview")
        }
        let level = window.level
        defer { window.level = level }
        for offset in [0, 2, 1, 0] {
            window.level = NSWindow.Level(rawValue: level.rawValue + offset)
            try await settle(100)
            expect(preview.level == window.level, "the preview stands at \(preview.level.rawValue), the panel at \(window.level.rawValue)")
            let order = NSWindow.windowNumbers(options: .allSpaces)?.map(\.intValue) ?? []
            if let above = order.firstIndex(of: window.windowNumber), let below = order.firstIndex(of: preview.windowNumber) {
                expect(above < below, "the preview stands above the panel")
            } else {
                expect(false, "the preview or the panel is not on screen")
            }
        }
        MainWindowController.shared.preview.hide()
        expect(preview.parent == nil && !preview.isVisible, "a hidden preview stays tied to the panel")
    }

    private static func imageText(_ manager: DeckSQLManager, _ folder: URL?) async throws {
        try await open(.horizontal)
        guard let image = store.items.first(where: { $0.itemType == .image }) else { throw Failure(description: "the image is missing") }
        let provider = image.dragItemProvider()
        let types = provider.registeredTypeIdentifiers
        expect(types.contains("public.png") && types.contains("public.file-url"), "a dragged image offers \(types)")
        let expectedName = "image_\(image.timestamp)-\(image.id ?? 0)"
        expect(provider.suggestedName == expectedName, "a dragged image suggests \(provider.suggestedName ?? "no name") instead of \(expectedName)")

        if image.hasOCRTextForImage {
            let position = store.items.firstIndex(of: image) ?? 0
            try await click(position)
            MainWindowController.shared.preview.show(item: image, relativeTo: panel.window)
            try await settle(2_500)
            if let preview = NSApp.windows.first(where: { $0 !== panel.window && $0.isVisible && $0.styleMask.contains(.nonactivatingPanel) }) {
                try await picture("image-preview", of: preview, folder)
                try await selectText(of: image, in: preview, folder)
                let whole = image.ocrTextForImage ?? ""
                ClipboardService.shared.copyRecognizedText(of: image)
                expect(pasteboard.string(forType: .string) == whole, "the button copies “\(pasteboard.string(forType: .string) ?? "no text")” instead of “\(whole)”")
                try await expectNewest(whole, from: image)
            }
            MainWindowController.shared.preview.hide()
            try await selectInScreenshot(manager, folder)
            try await press(KeyCode.return, "\r", .shift)
            expect(pasteboard.string(forType: .string)?.contains("4711") == true, "⇧Return pastes \(pasteboard.string(forType: .string) ?? "no text")")
        }
    }

    private static func pinning(_ folder: URL?) async throws {
        try await open(.horizontal)
        try await press(UInt16(kVK_ANSI_P), "π", .option)
        // The check keeps every window behind the desktop, so the level is not what it is in use.
        expect(viewModel.isPanelPinned && panel.window?.collectionBehavior.contains(.canJoinAllSpaces) == true, "⌥P does not keep the panel open on every Space")
        try await picture("pinned", folder)
        panel.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        try await settle(600)
        expect(panel.window?.isVisible == true, "a pinned panel closes when another window takes the keyboard")
        viewModel.pasteItem(try item(2))
        try await settle(600)
        expect(panel.window?.isVisible == true, "a pinned panel closes after pasting")
        try await press(KeyCode.escape, "\u{1B}")
        try await settle(600)
        expect(panel.window?.isVisible == true && viewModel.isPanelPinned, "Esc closes a pinned panel")
        try await press(UInt16(kVK_ANSI_W), "w", .command)
        try await settle(600)
        expect(panel.window?.isVisible == false && !viewModel.isPanelPinned, "⌘W does not close a pinned panel")
        try await open(.horizontal)
        panel.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        try await settle(600)
        expect(panel.window?.isVisible == false, "a panel that is not pinned stays open")
    }

    private static func rapidToggles() async throws {
        func check(_ open: Bool, _ failure: String) async throws {
            guard await MemOptBenchmark.wait(5, {
                panel.viewController.isPresented == open && panel.window?.isVisible == open && store.isPanelActive == open
            }) else { throw Failure(description: failure) }
        }

        var finishedOpening = false
        panel.toggleWindow { finishedOpening = true }
        guard !finishedOpening else {
            throw Failure(description: "panel opening did not animate")
        }
        panel.toggleWindow()
        try await check(false, "two shortcuts did not close the panel")

        panel.toggleWindow()
        panel.setPresented(true, animated: true)
        panel.toggleWindow()
        try await check(false, "a redundant show request swallowed the next shortcut")

        panel.toggleWindow()
        panel.toggleWindow()
        panel.toggleWindow()
        try await check(true, "three shortcuts did not reopen the panel")

        panel.toggleWindow()
        panel.toggleWindow()
        try await check(true, "a shortcut during dismissal did not reopen the panel")

        panel.showIfClosed()
        try await check(true, "opening Deck again changed an open panel")
        panel.toggleWindow()
        panel.showIfClosed()
        try await check(true, "opening Deck again during dismissal did not show the panel")
        panel.toggleWindow()
        try await check(false, "a shortcut did not close the panel")
        panel.showIfClosed()
        try await check(true, "opening Deck again did not show the panel")

        var completions = 0
        panel.returnToPreviousApp { completions += 1 }
        guard completions == 0 else { throw Failure(description: "paste dismissal did not animate") }
        panel.toggleWindow()
        try await check(false, "a shortcut stole focus back during paste dismissal")
        expect(completions == 1, "paste dismissal completed \(completions) times")
    }

    /// What a person gets who opens Deck again while it runs, through the event that Finder sends.
    private static func reopening() async throws {
        guard let delegate = AppDelegate.shared else { throw Failure(description: "no app delegate") }
        delegate.isInitialized = true
        func reopen() throws {
            _ = try NSAppleEventDescriptor(
                eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEReopenApplication),
                targetDescriptor: .currentProcess(),
                returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
            ).sendEvent(options: .noReply, timeout: 5)
        }
        func isOpen() -> Bool { panel.viewController.isPresented }
        func close() async throws {
            panel.setPresented(false, animated: false)
            guard await MemOptBenchmark.wait(5, { panel.window?.isVisible == false }) else {
                throw Failure(description: "the panel does not close")
            }
        }

        try await close()
        try reopen()
        guard await MemOptBenchmark.wait(5, isOpen) else { throw Failure(description: "opening Deck again does not show the panel") }

        // Finder also brings Deck to the front. A paste is still for the app that the person came from.
        try await close()
        guard let origin = NSWorkspace.shared.frontmostApplication, origin != .current else { throw Failure(description: "no other app is in front") }
        NSApp.activate(ignoringOtherApps: true)
        guard await MemOptBenchmark.wait(5, { NSWorkspace.shared.frontmostApplication == .current }) else {
            throw Failure(description: "Deck does not come to the front")
        }
        panel.forgetPreApp()
        try reopen()
        guard await MemOptBenchmark.wait(5, isOpen) else { throw Failure(description: "opening Deck again does not show the panel in front") }
        expect(NSWorkspace.shared.frontmostApplication == .current, "Deck is not in front any more, so this tells nothing")
        expect(panel.preApp == origin, "after opening Deck again, a paste goes to \(panel.preApp?.localizedName ?? "nothing") instead of \(origin.localizedName ?? "?")")

        try await close()
        UpdateNotificationManager.shared.lastClick = .now
        try reopen()
        try await settle(800)
        expect(!isOpen(), "a click on a notification shows the panel")
        UpdateNotificationManager.shared.lastClick = nil
        try reopen()
        try await settle(100)
        UpdateNotificationManager.shared.lastClick = .now
        try await settle(700)
        expect(!isOpen(), "a click on a notification that macOS tells of after reopening Deck shows the panel")
        UpdateNotificationManager.shared.lastClick = nil

        var prompts = 0
        MemOptIsolation.isProtected = true
        SecurityService.isolatedAuthentication = {
            prompts += 1
            try? await Task.sleep(for: .seconds(1.5))
            return true
        }
        try reopen()
        guard await MemOptBenchmark.wait(5, { prompts == 1 }) else { throw Failure(description: "no authentication") }
        try reopen()
        guard await MemOptBenchmark.wait(5, isOpen) else { throw Failure(description: "the panel does not open after authentication") }
        try await settle(800)
        expect(prompts == 1, "opening Deck again during authentication asks \(prompts) times")
        MemOptIsolation.isProtected = false
    }

    private static func editing(_ manager: DeckSQLManager) async throws {
        try await open(.horizontal)
        let old = try item(5)
        guard let id = old.id else { return }
        await manager.updateItemTags(ids: [id], tagId: 7)
        old.updateTag(7)
        expect(await store.replaceText(of: old, with: "Item 5: changed") != nil, "the edit is not saved")
        try await settle(1_000)
        try await open(.horizontal)
        let new = try item(5)
        expect(new.searchText == "Item 5: changed" && new.id == id, "the edited item says \(new.searchText) and has the id \(new.id ?? 0)")
        expect(new.timestamp == old.timestamp && new.tagId == 7 && new.appName == old.appName, "the edited item lost its place, tag or app")
        expect(store.items.filter { $0.searchText.hasPrefix("Item 5:") }.count == 1, "the item is there twice after editing")

        // ⌘E edits over the panel, which stays open behind it; closing with changes asks first.
        try await click(try position(4))
        try await press(UInt16(kVK_ANSI_E), "e", .command)
        try await settle(800)
        guard let editor = NSApp.windows.first(where: { $0.isVisible && $0.styleMask.contains(.titled) && $0 !== panel.window }),
              let text = textView(in: editor.contentView) else { throw Failure(description: "⌘E opens no editor") }
        expect(panel.window?.isVisible == true, "the panel closes while its item is edited")
        text.insertText(" more", replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.performClose(nil)
        try await settle(600)
        expect(editor.isVisible && editor.attachedSheet != nil, "closing an editor with changes asks nothing")
        if let sheet = editor.attachedSheet { editor.endSheet(sheet, returnCode: .alertThirdButtonReturn) }
        try await settle(800)
        let kept = try item(4).searchText
        expect(!editor.isVisible && kept.hasSuffix("notes"), "\"Don't Save\" keeps \(kept)")

        let doomed = try [item(6), item(7)]
        try await click(store.items.firstIndex(of: doomed[0]) ?? 0)
        try await click(store.items.firstIndex(of: doomed[1]) ?? 0, .command)
        expect(viewModel.markedItemIDs == doomed.compactMap(\.id), "before deleting, \(viewModel.markedItemIDs) are selected")
        let after = store.items.firstIndex(of: doomed[1]).map { store.items[$0 + 1].id } ?? nil
        // Several items are deleted after a question; the check answers it.
        let answer = Timer(timeInterval: 0.2, repeats: true) { _ in
            MainActor.assumeIsolated { if NSApp.modalWindow != nil { NSApp.stopModal(withCode: .alertFirstButtonReturn) } }
        }
        RunLoop.main.add(answer, forMode: .modalPanel)
        try await press(KeyCode.delete, "\u{7F}")
        answer.invalidate()
        try await settle(1_500)
        itemCount -= 2
        expect(store.items.count == itemCount, "deleting two items leaves \(store.items.count) instead of \(itemCount)")
        expect(after != nil && store.items.first(where: { $0.id == after }) != nil, "the item after the deleted ones is gone")
        viewModel.showItems(fromApp: "Mail")
        guard await MemOptBenchmark.wait(15, { !viewModel.hasPendingSearch }) else {
            throw Failure(description: "the search does not end; panel active \(store.isPanelActive), visible \(panel.window?.isVisible ?? false), pending result \(store.isSearchResultPending)")
        }
        expect(!store.items.isEmpty && store.items.allSatisfy { $0.appName == "Mail" }, "the filter shows items of \(Set(store.items.map(\.appName)))")
    }

    private static func rows(_ folder: URL?) async throws {
        for isCompact in [false, true] {
            viewModel.usesCompactRows = isCompact
            try await open(.vertical)
            viewModel.markedItemIDs = try [2, 3].compactMap { try item($0).id }
            try await settle()
            try await picture(isCompact ? "rows-compact" : "rows", folder)
        }
        for isCode in [false, true] {
            TextEditorWindow.shared.show(
                name: "Mail", icon: IconCache.shared.icon(forFile: apps[1].0),
                text: isCode ? "func greet(_ name: String) {\n    print(\"Hello, \\(name)\")\n}" : "Deck 办公室\n上海市徐汇区漕溪北路 100 号 12 楼\n电话 021-5555 0100",
                monospaced: isCode
            ) { _ in true }
            guard let editor = NSApp.windows.first(where: { $0.isVisible && $0.title == "Mail" }) else { throw Failure(description: "the editor does not open") }
            try await settle(600)
            if !isCode, let text = textView(in: editor.contentView) {
                text.insertText(" 分机 8", replacementRange: NSRange(location: NSNotFound, length: 0))
                try await settle()
            }
            try await picture(isCode ? "editor-code" : "editor", of: editor, folder)
            editor.close()
        }
    }
}
#endif
