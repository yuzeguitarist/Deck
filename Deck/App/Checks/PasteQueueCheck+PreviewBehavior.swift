// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// What the preview beside the Paste Stack does (DECK_MEMOPT_SCENARIO=paste-queue, or only this with DECK_MEMOPT_RUN=preview,
// or a part of it with preview-contents, -pointer, -windows, -edges or -copies).

import AppKit
import SwiftUI

extension PasteQueueCheck {
    private static var hud: PasteQueueHUDController { .shared }
    private static var board: NSPasteboard { ClipboardService.shared.pasteboard }

    static func previews(_ capsule: NSWindow, run: String, _ folder: URL?) async throws {
        SmartRuleService.shared.debugSuspendRuleEvaluation = true
        defer { SmartRuleService.shared.debugSuspendRuleEvaluation = false }
        if run == "preview-times" { return try await previewTimes(capsule) }
        if run == "preview-pictures", let folder { return try await previewPictures(capsule, folder) }
        let checks: [(name: String, check: (NSWindow) async throws -> Void)] = [
            ("contents", wholeContents), ("contents", otherTexts), ("contents", pictures), ("pointer", way), ("pointer", endings), ("windows", keyboard),
            ("windows", twoOwners), ("edges", everyEdge), ("edges", codes), ("copies", onlyInMemory), ("copies", copies)
        ]
        let chosen = checks.filter { run == "preview" || run == "preview-\($0.name)" }
        guard !chosen.isEmpty else { throw Failure(description: "there is no run \(run), or it needs DECK_MEMOPT_OUTPUT") }
        for (_, check) in chosen { try await check(capsule) }
    }

    /// What is seen of the preview, without the room for its shadow.
    static func previewFrame(_ capsule: NSWindow) -> CGRect? {
        beside(capsule)?.frame.insetBy(dx: PreviewChromeMetrics.outerPadding / 2, dy: PreviewChromeMetrics.outerPadding / 2)
    }

    /// Opens the preview of a row with the pointer.
    @discardableResult
    private static func open(_ index: Int, _ capsule: NSWindow) async throws -> Pointer {
        let pointer = Pointer(over: capsule)
        let item = queue.entries[index].payload
        try await pointer.rest(on: row(index)) { hud.preview.item === item }
        guard hud.preview.item === item else { throw Failure(description: "row \(index) opens no preview") }
        return pointer
    }

    private static func closes(_ capsule: NSWindow, _ event: String) async {
        let isClosed = await MemOptBenchmark.wait(5) { beside(capsule) == nil && hud.preview.item == nil }
        expect(isClosed, "the preview stays after \(event)")
    }

    private static func click(_ window: NSWindow, at point: NSPoint, dragging by: CGFloat = 0) async throws {
        func send(_ type: NSEvent.EventType, _ y: CGFloat) {
            guard let event = NSEvent.mouseEvent(
                with: type, location: window.convertPoint(fromScreen: NSPoint(x: point.x, y: point.y + y)), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ) else { return }
            window.sendEvent(event)
        }
        send(.leftMouseDown, 0)
        if by != 0 {
            for step in 1...12 {
                send(.leftMouseDragged, by * CGFloat(step) / 12)
                try await Task.sleep(for: .milliseconds(16))
            }
            // The hand waits over another row for longer than a preview takes to open.
            for step in 0..<Int(HoverPreview<UUID>.rest * 150) {
                send(.leftMouseDragged, by - CGFloat(step % 2))
                try await Task.sleep(for: .milliseconds(20))
            }
            expect(hud.preview.item == nil, "the preview stays while a row is dragged")
        }
        send(.leftMouseUp, by)
    }

    // MARK: - Pointer

    static func way(_ capsule: NSWindow) async throws {
        let items = (1...5).map { makeTextItem("Item \($0)\n" + longText(lines: 80)) }
        try await stack(items.map { ($0, false) }, at: try middle())
        for (start, corner) in [(4, CGFloat(0.95)), (0, 0.05), (2, 0.5)] {
            let pointer = try await open(start, capsule)
            guard let frame = previewFrame(capsule) else { throw Failure(description: "no preview") }
            // The farthest corner, which leads over the other rows.
            let isRight = frame.midX > hud.capsuleFrame.midX
            let goal = NSPoint(x: isRight ? frame.minX + 24 : frame.maxX - 24, y: frame.minY + frame.height * corner)
            try await pointer.glide(to: goal, for: 400)
            expect(hud.preview.item === items[start], "on the way from row \(start) to its preview, that of another row opens")
            try await Task.sleep(for: .seconds(HoverPreview<UUID>.halt * 3))
            expect(hud.preview.item === items[start], "the preview of row \(start) closes while the pointer is in it")
            try await pointer.rest(on: row(1)) { hud.preview.item === items[1] }
            expect(hud.preview.item === items[1], "from the preview back to another row, that of row \(start) stays")
            pointer.move(to: NSPoint(x: hud.capsuleFrame.midX, y: hud.capsuleFrame.maxY + 300))
            await closes(capsule, "the pointer has left both")
        }

        // The stack grows while the pointer is in the preview, for one when something is copied there.
        let pointer = try await open(4, capsule)
        guard let frame = previewFrame(capsule) else { throw Failure(description: "no preview") }
        try await pointer.glide(to: NSPoint(x: frame.midX, y: frame.midY))
        queue.handlePasteStackCapture(PasteStackCaptureEvent(item: makeTextItem("One more"), isEphemeral: false, changeCount: 2_000))
        try await settle()
        pointer.move(to: NSPoint(x: frame.midX + 5, y: frame.midY))
        expect(hud.preview.item === items[4] && previewFrame(capsule) == frame, "another copy moves or changes the preview under the pointer")

        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu())
        pointer.move(to: NSPoint(x: frame.midX, y: frame.maxY + 300))
        try await Task.sleep(for: .seconds(HoverPreview<UUID>.halt * 3))
        expect(hud.preview.item === items[4], "the preview closes below its own menu")
        NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: NSMenu())
        await closes(capsule, "its menu has closed and the pointer is elsewhere")

        guard let first = queue.entries.first?.id else { return }
        try await pointer.rest(on: row(1)) { hud.preview.item === items[1] }
        hud.preview.toggle(first)
        _ = await MemOptBenchmark.wait(5) { hud.preview.item === items[0] }
        expect(hud.preview.item === items[0], "VoiceOver cannot open a preview")
        hud.preview.toggle(first)
        await closes(capsule, "VoiceOver has closed it")
    }

    /// Everything that ends a preview, and what the rows did before they had one.
    static func endings(_ capsule: NSWindow) async throws {
        let items = (1...5).map { makeTextItem("Item \($0)\n" + longText(lines: 80)) }
        func again() async throws { try await stack(items.map { ($0, false) }, at: try middle()) }

        try await again()
        try await open(1, capsule)
        try await click(capsule, at: row(1))
        await closes(capsule, "a click on its row")
        _ = await MemOptBenchmark.wait(5) { queue.entries.count == 4 }
        expect(queue.entries.map(\.payload.searchText) == [0, 2, 3, 4].map { items[$0].searchText }, "a click does not paste the row")

        try await again()
        try await open(0, capsule)
        expect(sendKeyEvent(code: Int(queue.cachedVKeyCode), flags: .maskCommand, isAutorepeat: false), "⌘V does not belong to the stack while a preview is open")
        _ = await MemOptBenchmark.wait(5) { queue.entries.count == 4 }
        expect(board.string(forType: .string) == items[0].searchText, "⌘V does not paste the next item while a preview is open")
        expect(hud.preview.item !== items[0], "the preview stays after its item was pasted")

        try await again()
        try await open(2, capsule)
        try await click(capsule, at: NSPoint(x: hud.capsuleFrame.maxX - PasteQueueHUDMetrics.horizontalInset - 19, y: row(2).y))
        _ = await MemOptBenchmark.wait(5) { queue.entries.count == 4 }
        expect(queue.entries.count == 4 && hud.preview.item !== items[2], "the preview stays after its row was removed")

        try await again()
        try await open(3, capsule)
        try await click(capsule, at: row(3), dragging: (PasteQueueHUDMetrics.rowHeight + PasteQueueHUDMetrics.rowSpacing) * 2)
        _ = await MemOptBenchmark.wait(5) { queue.entries.first?.payload !== items[0] || queue.entries[1].payload === items[3] }
        expect(queue.entries[1].payload === items[3], "dragging a row does not move it")

        let workspace = NSWorkspace.shared.notificationCenter
        let ends: [(String, () -> Void)] = [
            ("the stack has closed", { queue.closeQueue() }), ("the stack was cleared", { queue.clearQueue(keepCollectingOpen: true) }),
            ("the session was left", { workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil) }),
            ("the displays went to sleep", { workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil) })
        ]
        for (name, end) in ends {
            try await again()
            try await open(1, capsule)
            end()
            expect(beside(capsule) == nil && hud.preview.item == nil, "the preview stays when \(name)")
        }

        // A queue that only pastes stays when the Mac locks, its preview does not.
        queue.closeQueue(style: .immediate)
        queue.toggleQueueMode()
        items.forEach { queue.addToQueue($0) }
        try await settle()
        try await open(1, capsule)
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        expect(queue.isQueueMode && hud.preview.item == nil, "the preview of a queue stays when the Mac locks")
        queue.closeQueue(style: .immediate)
    }

    // MARK: - Windows

    /// The keyboard stays with the app in front, also when the preview is clicked.
    static func keyboard(_ capsule: NSWindow) async throws {
        try await stack([(makeTextItem(longText(lines: 80)), false)], at: try middle())
        let pointer = try await open(0, capsule)
        _ = await MemOptBenchmark.wait(10) { shownText(capsule) != nil }
        guard let window = beside(capsule), let text = shownText(capsule) else { throw Failure(description: "no preview") }
        try await pointer.glide(to: NSPoint(x: window.frame.midX, y: window.frame.midY))
        for count in 1...2 {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: 70, y: window.frame.height - 60), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1
                ).map { NSApp.postEvent($0, atStart: false) }
            }
        }
        _ = await MemOptBenchmark.wait(5) { text.selectedRange().length > 0 }
        expect(text.selectedRange().length > 0, "a double click in the preview selects no word")
        expect(!window.canBecomeKey && !window.canBecomeMain && window.styleMask.contains(.nonactivatingPanel), "the preview can take the keyboard")
        expect(NSApp.keyWindow == nil && !NSApp.isActive, "a click in the preview brings Deck to the front")
        let code = QRCodeOverlayPanel(contentRect: .zero, takesKeyboard: hud.preview.hasKeyboard)
        expect(!code.canBecomeKey && code.styleMask.contains(.nonactivatingPanel), "a QR code from the stack takes the keyboard")

        let isShared = DeckUserDefaults.showDuringScreenShare
        DeckUserDefaults.showDuringScreenShare = false
        hud.configureWindowSharing()
        expect(window.sharingType == .none, "the preview is seen while the screen is shared")
        DeckUserDefaults.showDuringScreenShare = isShared
        queue.closeQueue(style: .immediate)
    }

    /// The panel and the stack show previews at the same time, and neither touches that of the other.
    static func twoOwners(_ capsule: NSWindow) async throws {
        let stand = NSWindow(contentRect: NSRect(origin: try middle(), size: NSSize(width: 400, height: 200)), styleMask: .borderless, backing: .buffered, defer: false)
        stand.isReleasedWhenClosed = false
        hide(stand)
        stand.orderFrontRegardless()
        defer { stand.close() }
        let panel = MainWindowController.shared.preview
        let card = makeImageItem(), item = makeTextItem(longText(lines: 40))
        panel.show(item: card, relativeTo: stand)
        try await settle()
        guard let window = panel.window, window.isVisible else { throw Failure(description: "the panel has no preview") }
        let frame = window.frame
        func isUntouched() -> Bool { window.isVisible && window.frame == frame && window.parent === stand && panel.item === card }

        try await stack([(item, false), (makeImageItem(), false)], at: try middle())
        let pointer = try await open(0, capsule)
        expect(beside(capsule) !== window && isUntouched(), "the preview of the stack takes that of the panel")
        try await pointer.rest(on: row(1)) { hud.preview.item === queue.entries[1].payload }
        expect(isUntouched(), "another row changes the preview of the panel")
        try await selections(window, beside(capsule))
        queue.closeQueue(style: .immediate)
        expect(isUntouched(), "the stack closes the preview of the panel")

        try await stack([(item, false)], at: try middle())
        try await open(0, capsule)
        let place = beside(capsule)?.frame
        panel.syncPosition(relativeTo: stand)
        panel.syncAppearance(NSAppearance(named: .darkAqua))
        panel.hide()
        panel.releaseResources()
        try await settle()
        expect(hud.preview.item === item && beside(capsule)?.frame == place && beside(capsule)?.appearance == nil, "the panel hides, moves or changes the preview of the stack")
        queue.closeQueue(style: .immediate)
    }

    /// Text that is selected in a picture belongs to the window that it is selected in.
    private static func selections(_ panel: NSWindow, _ stack: NSWindow?) async throws {
        let line = RecognizedLine(text: "deck", boxes: (0..<4).map { CGRect(x: 0.1 + 0.2 * CGFloat($0), y: 0.4, width: 0.2, height: 0.2) })
        func selection(in window: NSWindow?) -> ImageTextSelection.TextView? {
            func find(_ view: NSView) -> ImageTextSelection.TextView? { view as? ImageTextSelection.TextView ?? view.subviews.lazy.compactMap(find).first }
            return window?.contentView.flatMap(find)
        }
        _ = await MemOptBenchmark.wait(10) { selection(in: stack) != nil && selection(in: panel) != nil }
        guard let stack, let view = selection(in: stack), selection(in: panel) != nil else {
            expect(false, "a picture has no text to select")
            return
        }
        // The real recognition of this picture finds nothing and answers first.
        await view.recognition?.value
        view.page = RecognizedPage([line])
        let word = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: word, modifierFlags: [], timestamp: 0, windowNumber: stack.windowNumber, context: nil, eventNumber: 0, clickCount: 3, pressure: 1)
        }
        event(.leftMouseDown).map(view.mouseDown)
        expect(ImageTextSelection.selectedText(in: stack) == "deck", "a triple click selects “\(ImageTextSelection.selectedText(in: stack) ?? "nothing")”")
        expect(MainWindowController.shared.preview.selectedImageText == nil, "⌘C in the panel would copy what is selected beside the stack")
        guard let menu = event(.rightMouseDown).flatMap(view.menu), menu.items.count == 1 else {
            expect(false, "text that is selected in a picture beside the stack cannot be copied")
            return
        }
        menu.performActionForItem(at: 0)
        expect(board.string(forType: .string) == "deck", "the menu copies “\(board.string(forType: .string) ?? "nothing")”")
    }

    /// Wherever the stack is, its preview is whole on the same screen and beside it.
    static func everyEdge(_ capsule: NSWindow) async throws {
        for (number, screen) in NSScreen.screens.map(\.visibleFrame).enumerated() {
            for x in [0, 0.5, 1] as [CGFloat] {
                for y in [0, 0.5, 1] as [CGFloat] {
                    let place = NSPoint(
                        x: screen.minX + (screen.width - PasteQueueHUDMetrics.width) * x, y: screen.minY + (screen.height - PasteQueueHUDMetrics.height(for: .items(count: 2))) * y
                    )
                    try await stack([(makeTextItem("Text"), false), (makeImageItem(), false)], at: place)
                    let pointer = Pointer(over: capsule)
                    for index in 0...1 {
                        let item = queue.entries[index].payload
                        try await pointer.rest(on: row(index)) { hud.preview.item === item }
                        guard let frame = previewFrame(capsule) else {
                            expect(false, "on screen \(number) at \(x), \(y) there is no preview")
                            continue
                        }
                        expect(screen.contains(frame), "on screen \(number) at \(x), \(y) the preview \(frame) leaves \(screen)")
                        expect(!frame.intersects(hud.capsuleFrame), "on screen \(number) at \(x), \(y) the preview \(frame) covers the stack \(hud.capsuleFrame)")
                    }
                }
            }
        }
        queue.closeQueue(style: .immediate)
    }

    /// The QR code follows the stack to another screen, and a click leaves none behind.
    static func codes(_ capsule: NSWindow) async throws {
        let code = QRCodeWindowController(takesKeyboard: false)
        code.createWindow()
        guard let window = code.window, let url = URL(string: "https://example.com") else { throw Failure(description: "the QR code has no window") }
        hide(window)
        let stand = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        stand.isReleasedWhenClosed = false
        hide(stand)
        stand.orderFrontRegardless()
        defer { stand.close() }
        func visible() -> [CGRect] { NSApp.windows.filter { $0 is QRCodeOverlayPanel && $0.isVisible }.map(\.frame) }
        for screen in NSScreen.screens + NSScreen.screens.prefix(1) {
            stand.setFrame(CGRect(x: screen.frame.midX, y: screen.frame.midY, width: 100, height: 100), display: false)
            code.show(url: url, relativeTo: stand)
            expect(visible() == [screen.frame], "on the screen \(screen.frame) there are QR codes at \(visible())")
        }
        expect(NSApp.keyWindow == nil && !NSApp.isActive, "a QR code from the stack brings Deck to the front")
        try await click(window, at: NSPoint(x: window.frame.minX + 40, y: window.frame.minY + 40))
        let isGone = await MemOptBenchmark.wait(5) { visible().isEmpty }
        expect(isGone, "after a click QR codes stay at \(visible())")
        code.hide()
    }

    // MARK: - Contents

    /// A picture is drawn as a picture, also after the panel was open and has closed.
    static func pictures(_ capsule: NSWindow) async throws {
        ClipItemThumbnailDecodeGate.shared.beginPanelClose()
        defer { ClipItemThumbnailDecodeGate.shared.reopenPanel() }
        try await stack([(makeImageItem(), false), (try largeImage(), true)], at: try middle())
        let pointer = Pointer(over: capsule)
        // A pointer that only crosses the row leaves no work behind.
        let crossed = queue.entries[1].payload
        for _ in 0..<5 {
            pointer.move(to: row(1))
            try await Task.sleep(for: .milliseconds(10))
        }
        pointer.move(to: NSPoint(x: hud.capsuleFrame.midX, y: hud.capsuleFrame.maxY + 300))
        try await Task.sleep(for: .seconds(1))
        let wanted = hud.preview.previewFrame(for: PreviewWindowHeight.forItem(crossed).windowSize, beside: capsule).size, scale = capsule.backingScaleFactor
        let width = wanted.width - PreviewChromeMetrics.outerPadding, height = wanted.height - PreviewChromeMetrics.outerPadding - PreviewChromeMetrics.infoBarHeight
        let key = "\(crossed.uniqueId)|\(Int(width * scale))x\(Int(height * scale))"
        expect(ClipboardImagePreviewCache.image(forKey: key as NSString) == nil, "a picture is read for a pointer that has gone")
        let looks: [(NSColor) -> Bool] = [{ $0.redComponent > $0.blueComponent + 0.25 }, { $0.blueComponent > $0.redComponent + 0.5 }]
        for (index, isRight) in looks.enumerated() {
            let item = queue.entries[index].payload
            try await pointer.rest(on: row(index)) { hud.preview.item === item }
            func middle() -> NSColor? {
                guard let view = beside(capsule)?.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                return bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh * 2 / 5)?.usingColorSpace(.sRGB)
            }
            _ = await MemOptBenchmark.wait(10) { middle().map(isRight) == true }
            let color = middle()
            if index == 1 { expect(ClipboardImagePreviewCache.image(forKey: key as NSString) != nil, "the preview of a picture does not keep \(key)") }
            expect(color.map(isRight) == true, "the preview of picture \(index) shows \(color.map(String.init(describing:)) ?? "nothing") in its middle")
        }
        queue.closeQueue(style: .immediate)
    }

    /// What is in no history can be read, and stays out of the history and off the disk, also what is copied from it.
    static func onlyInMemory(_ capsule: NSWindow) async throws {
        let note = "nobody-else-\(UUID().uuidString)"
        let item = makeTextItem("\(note) in a text\n" + longText(lines: 60))
        let count = await DeckSQLManager.shared.count()
        try await stack([(item, true), (makeCodeItem("let token = \"\(note)\"\n" + longCode(lines: 30)), true)], at: try middle())
        let pointer = try await open(0, capsule)
        _ = await MemOptBenchmark.wait(10) { shownText(capsule) != nil }
        guard let text = shownText(capsule) else { throw Failure(description: "no text in the preview") }
        expect(text.string == item.searchText, "the preview does not show all of a text that is only in the memory")

        // What the system's own menu does. It would copy to the clipboard of the Mac, so the check copies instead of it.
        NotificationCenter.default.post(name: NSMenu.willSendActionNotification, object: NSMenu())
        board.clearContents()
        board.setString(note, forType: .string)
        NotificationCenter.default.post(name: NSMenu.didSendActionNotification, object: NSMenu())
        expectTransientCopy(note, "the menu")
        try await pointer.rest(on: row(1)) { hud.preview.item === queue.entries[1].payload }
        ClipboardService.shared.copyPlainTextFromDeck(note, sourceItem: queue.entries[1].payload, from: hud.preview.copyOrigin(of: queue.entries[1].payload))
        expectTransientCopy(note, "a button")
        await ClipboardService.shared.checkForChanges()
        try await settle()
        expect(queue.entries.count == 3 && queue.entries.last?.isEphemeral == true, "what is copied from the preview does not join the stack once")
        queue.closeQueue(style: .immediate)
        try await settle()

        let picture = try largeImage()
        func isKept() -> Bool { ClipboardImagePreviewCache.image(forKey: key as NSString) != nil }
        var key = ""
        try await stack([(picture, true)], at: try middle())
        try await open(0, capsule)
        if let frame = previewFrame(capsule), let scale = beside(capsule)?.backingScaleFactor {
            key = "\(picture.uniqueId)|\(Int(frame.width * scale))x\(Int((frame.height - PreviewChromeMetrics.infoBarHeight) * scale))"
        }
        expect(isKept(), "the preview of a picture does not keep \(key)")
        queue.closeQueue(style: .immediate)
        expect(!isKept(), "a closed stack leaves a picture in the memory")
        // The stack also closes while the picture is still being read.
        try await stack([(picture, true)], at: try middle())
        let hand = Pointer(over: capsule)
        for _ in 0..<5 {
            hand.move(to: row(0))
            try await Task.sleep(for: .milliseconds(10))
        }
        queue.closeQueue(style: .immediate)
        try await Task.sleep(for: .seconds(1))
        expect(!isKept(), "a picture that was being read when the stack closed stays in the memory")

        let after = await DeckSQLManager.shared.count()
        expect(after == count, "a preview brings \(after - count) items into the history")
        let isForgotten = await MemOptBenchmark.wait(5) { hud.preview.entries.isEmpty }
        let isCached = await SmartContentCache.shared.hasCached(id: item.uniqueId)
        expect(isForgotten && !isCached, "a closed stack leaves something of its contents in the memory")
        for root in [MemOptIsolation.active?.storage, ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]].compactMap({ $0 }) {
            for file in try FileManager.default.subpathsOfDirectory(atPath: root).map({ URL(fileURLWithPath: root).appendingPathComponent($0) }) {
                let isThere = (try? Data(contentsOf: file))?.range(of: Data(note.utf8)) != nil
                expect(!isThere, "what was only in the memory is in \(file.lastPathComponent)")
            }
        }
    }

    private static func expectTransientCopy(_ text: String, _ name: String) {
        expect(board.string(forType: .string) == text, "\(name) copies “\(board.string(forType: .string) ?? "nothing")”")
        expect(board.types?.contains(ClipboardService.shared.transientPasteboardType) == true, "\(name) copies for the histories of all apps")
    }

    /// A copy from the preview is a copy like any other: it is saved, and it joins the stack while that collects.
    static func copies(_ capsule: NSWindow) async throws {
        let item = makeTextItem("Write to \(UUID().uuidString)@example.com or call\n" + longText(lines: 10))
        for isCollecting in [true, false] {
            let part = "part-\(UUID().uuidString)"
            if isCollecting {
                try await stack([(item, false)], at: try middle())
            } else {
                queue.closeQueue(style: .immediate)
                queue.toggleQueueMode()
                queue.addToQueue(item)
                try await settle()
            }
            try await open(0, capsule)
            ClipboardService.shared.copyPlainTextFromDeck(part, sourceItem: item, from: hud.preview.copyOrigin(of: item))
            await ClipboardService.shared.checkForChanges()
            expect(board.string(forType: .string) == part, "the copied part is not on the clipboard")
            expect(board.types?.contains(ClipboardService.shared.transientPasteboardType) == false, "other histories do not see the copied part")
            let joined = queue.entries.filter { $0.payload.searchText == part }
            expect(joined.count == (isCollecting ? 1 : 0), "with \(isCollecting ? "a collecting stack" : "a queue") a copy from the preview is \(joined.count) times in it")
            expect(joined.allSatisfy { !$0.isEphemeral && $0.payload.appName == item.appName }, "the copied part has lost where it comes from")
            var isSaved = false
            for _ in 0..<50 where !isSaved {
                try await Task.sleep(for: .milliseconds(100))
                isSaved = await DeckSQLManager.shared.fetchAll(limit: 10).contains { $0.searchText == part }
            }
            expect(isSaved, "a part copied from the preview is not in the history")
        }
        queue.closeQueue(style: .immediate)
    }
}
#endif
