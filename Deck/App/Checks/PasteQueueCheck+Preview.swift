// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// The preview beside the Paste Stack (DECK_MEMOPT_SCENARIO=paste-queue, or only this with DECK_MEMOPT_RUN=preview).
// A pointer of the check's own rests on rows, goes to the preview and scrolls there.

import AppKit

extension PasteQueueCheck {
    /// What stands beside the stack.
    static func beside(_ capsule: NSWindow) -> NSWindow? {
        capsule.childWindows?.first(where: \.isVisible)
    }

    /// The text that scrolls beside the stack.
    static func shownText(_ capsule: NSWindow) -> NSTextView? {
        beside(capsule)?.contentView.flatMap(PanelCheck.scrollView)?.documentView as? NSTextView
    }

    /// The middle of a row, counted from the top, while the list is not scrolled.
    static func row(_ index: Int) -> NSPoint {
        let stack = PasteQueueHUDController.shared.capsuleFrame
        let step = PasteQueueHUDMetrics.rowHeight + PasteQueueHUDMetrics.rowSpacing
        return NSPoint(x: stack.midX, y: stack.maxY - PasteQueueHUDMetrics.headerHeight - step * CGFloat(index) - PasteQueueHUDMetrics.rowHeight / 2)
    }

    /// Opens an empty stack with its lower left corner at a place, and fills it.
    static func stack(_ items: [(item: ClipboardItem, isEphemeral: Bool)], at place: NSPoint) async throws {
        queue.closeQueue(style: .immediate)
        DeckUserDefaults.pasteQueueHUDPosition = place
        queue.startPasteStackFromMenuBar()
        for (index, entry) in items.enumerated() {
            queue.handlePasteStackCapture(PasteStackCaptureEvent(item: entry.item, isEphemeral: entry.isEphemeral, changeCount: 1_000 + index))
        }
        try await settle()
    }

    static func middle() throws -> NSPoint {
        guard let screen = NSScreen.screens.first?.visibleFrame else { throw Failure(description: "there is no screen") }
        return NSPoint(x: (screen.midX - PasteQueueHUDMetrics.width / 2).rounded(), y: screen.midY.rounded())
    }

    static func longText(lines: Int) -> String {
        (1...lines).map { "Line \($0) of a long text that nobody can read in a window of a few lines" }.joined(separator: "\n") + "\nthe very end"
    }

    static func longCode(lines: Int) -> String {
        "import Foundation\n\n" + (1...lines).map { "func step\($0)(_ value: Int) -> String { return \"step \\(value + \($0))\" } // a comment" }.joined(separator: "\n") + "\nlet theVeryEnd = true"
    }

    // MARK: - Whole contents

    static func wholeContents(_ capsule: NSWindow) async throws {
        let texts: [(name: String, item: ClipboardItem)] = [
            ("a long text", makeTextItem(longText(lines: 400))), ("a very long text", makeTextItem(longText(lines: 6_000))),
            ("a huge text", makeTextItem(longText(lines: 24_000))),
            ("long code", makeCodeItem(longCode(lines: 400))), ("very long code", makeCodeItem(longCode(lines: 6_000)))
        ]
        for (name, item) in texts {
            try await stack([(item, false)], at: try middle())
            let pointer = Pointer(over: capsule)
            try await pointer.rest(on: row(0)) { beside(capsule) != nil }
            guard let window = beside(capsule), let content = window.contentView else {
                expect(false, "nothing shows beside \(name)")
                continue
            }
            try await settle()
            guard let scroll = PanelCheck.scrollView(in: content), let text = scroll.documentView as? NSTextView else {
                expect(false, "\(name) cannot scroll: beside the stack are \(window.frame.width) × \(window.frame.height) points without a scroll view")
                continue
            }
            expect(!window.ignoresMouseEvents, "the pointer cannot reach \(name)")
            try await pointer.glide(to: NSPoint(x: window.frame.midX, y: window.frame.midY))
            try await pullScrollBar(scroll, name)
            try await scrollToEnd(scroll)
            try await settle()
            expect(beside(capsule) === window, "\(name) closes while it scrolls")
            let last = item.searchText.split(separator: "\n").last.map(String.init) ?? ""
            expect(text.string.hasSuffix(last), "\(name) ends with “\(text.string.suffix(30))” instead of “\(last)”")
            guard let layout = text.layoutManager, let container = text.textContainer else { continue }
            let end = NSRange(location: text.string.utf16.count - last.utf16.count, length: last.utf16.count)
            let place = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: end, actualCharacterRange: nil), in: container)
                .offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
            var seen = text.visibleRect
            seen.size.height -= PreviewChromeMetrics.infoBarHeight
            expect(
                seen.minY <= place.minY && place.maxY <= seen.maxY,
                "\(name) shows \(seen) at its end, and its last line is at \(place)"
            )
        }
        queue.closeQueue(style: .immediate)
    }

    /// From one text to another, each begins at its first line, also when the one before it was scrolled.
    static func otherTexts(_ capsule: NSWindow) async throws {
        let items = [longText(lines: 300), "Two\nlines", longText(lines: 6_000), longText(lines: 120)].map(makeTextItem)
        try await stack(items.map { ($0, false) }, at: try middle())
        let pointer = Pointer(over: capsule)
        for (index, item) in (items + items.reversed().dropFirst()).enumerated() {
            let place = items.firstIndex { $0 === item } ?? 0
            try await pointer.rest(on: row(place)) { shownText(capsule)?.string == item.searchText }
            guard let text = shownText(capsule), let scroll = text.enclosingScrollView, text.string == item.searchText,
                  let layout = text.layoutManager, let container = text.textContainer else {
                expect(false, "text \(index) has no preview")
                continue
            }
            expect(abs(scroll.contentView.bounds.minY + scroll.contentInsets.top) < 1, "text \(index) begins \(scroll.contentView.bounds.minY) points down")
            _ = await MemOptBenchmark.wait(3) { !layout.hasNonContiguousLayout }
            let room = scroll.contentView.bounds.height - scroll.contentInsets.top - scroll.contentInsets.bottom
            let rest = text.frame.height - max(room, layout.usedRect(for: container).height + text.textContainerInset.height * 2)
            expect(abs(rest) < 2, "text \(index) has \(rest) points of nothing after its last line")
            try await scrollToEnd(scroll)
        }
        queue.closeQueue(style: .immediate)
    }

    /// The scroll bar shows once something scrolls, and follows the pointer.
    private static func pullScrollBar(_ scroll: NSScrollView, _ name: String) async throws {
        guard let window = scroll.window, let bar = scroll.verticalScroller else { throw Failure(description: "\(name) has no scroll bar") }
        if let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -2, wheel2: 0, wheel3: 0), let event = NSEvent(cgEvent: wheel) {
            scroll.scrollWheel(with: event)
        }
        try await Task.sleep(for: .milliseconds(100))
        let knob = bar.convert(bar.rect(for: .knob), to: nil), start = scroll.contentView.bounds.minY
        for (type, distance) in [(NSEvent.EventType.leftMouseDown, 0), (.leftMouseDragged, 20), (.leftMouseDragged, 60), (.leftMouseUp, 60)] as [(NSEvent.EventType, CGFloat)] {
            NSEvent.mouseEvent(
                with: type, location: NSPoint(x: knob.midX, y: knob.midY - distance), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ).map { NSApp.postEvent($0, atStart: false) }
        }
        _ = await MemOptBenchmark.wait(5) { scroll.contentView.bounds.minY > start + 100 }
        expect(scroll.contentView.bounds.minY > start + 100, "\(name) does not follow its scroll bar: \(start) to \(scroll.contentView.bounds.minY)")
    }

    /// Turns the wheel until nothing moves any more.
    static func scrollToEnd(_ scroll: NSScrollView) async throws {
        var before = CGFloat.nan
        var still = 0
        for _ in 0..<2_000 {
            guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -400, wheel2: 0, wheel3: 0),
                  let event = NSEvent(cgEvent: wheel) else { throw Failure(description: "no wheel") }
            scroll.scrollWheel(with: event)
            try await Task.sleep(for: .milliseconds(4))
            still = scroll.contentView.bounds.minY == before ? still + 1 : 0
            before = scroll.contentView.bounds.minY
            if still == 40 { return }
        }
        throw Failure(description: "the wheel comes to no end")
    }

    /// As the history gives it to the stack: only the beginning is in the memory.
    private static func stored(_ text: String) async throws -> ClipboardItem {
        let manager = DeckSQLManager.shared
        let id = await manager.insert(item: makeTextItem(text), scheduleSemanticEmbedding: false)
        guard let item = await manager.fetchAll(limit: 5).first(where: { $0.id == id }), item.listText.count < text.count else {
            throw Failure(description: "a long text comes whole from the history")
        }
        return item
    }

    /// A screenshot of a large display, which no camera or compression makes smaller.
    static func largeImage() throws -> ClipboardItem {
        let (width, height) = (5_760, 3_600)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw Failure(description: "no large image") }
        context.setFillColor(red: 0.1, green: 0.6, blue: 0.3, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for index in 0..<20_000 {
            context.setFillColor(red: CGFloat(index * 7 % 255) / 255, green: CGFloat(index * 13 % 255) / 255, blue: CGFloat(index * 29 % 255) / 255, alpha: 1)
            context.fill(CGRect(x: index * 7_919 % width, y: index * 104_729 % height, width: 37, height: 19))
        }
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: width * 2 / 5, y: height * 2 / 5, width: width / 5, height: height / 4))
        guard let image = context.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw Failure(description: "no large image")
        }
        return ClipboardItem(
            pasteboardType: .png, data: data, previewData: nil, timestamp: Int64(Date().timeIntervalSince1970), appPath: "", appName: "Screenshot",
            searchText: "", contentLength: data.count, itemType: .image
        )
    }

    // MARK: - Pictures

    /// The stack with its preview as they are on the screen, in both appearances and at every edge.
    static func previewPictures(_ capsule: NSWindow, _ folder: URL) async throws {
        guard let screen = NSScreen.screens.first?.visibleFrame else { throw Failure(description: "there is no screen") }
        DeckUserDefaults.enableLinkPreview = false
        let width = PasteQueueHUDMetrics.width
        let notes = (1...30).map { "## Part \($0)\n\nSome **bold** words, a [link](https://example.com/\($0)) and `code`.\n\n- one\n- two\n" }
        let items = [
            makeTextItem("代码块预览问题 {\n" + longText(lines: 60)), makeCodeItem(longCode(lines: 60)), try largeImage(), makeTextItem(notes.joined(separator: "\n")),
            makeColorItem("#FF9500"), makeFileItem("/System/Library/CoreServices/SystemVersion.plist")
        ].map { ($0, false) }
        let others = [makeURLItem("https://deckclip.app/plugins"), makeTextItem("1280 * 3 + 52 ="), makeImageItem(), makeTextItem("hi")].map { ($0, true) }
        let places: [(name: String, place: NSPoint, items: [(item: ClipboardItem, isEphemeral: Bool)], rows: [Int])] = [
            ("corner", NSPoint(x: screen.maxX - width - 20, y: screen.minY + 20), items, [0, 1, 2, 3, 4, 5]),
            ("middle", NSPoint(x: screen.midX - width / 2, y: screen.midY - 100), others, [0, 1, 2, 3]),
            ("top-left", NSPoint(x: screen.minX, y: screen.maxY), [items[0]], [0]),
            ("bottom-left", NSPoint(x: screen.minX, y: screen.minY), [items[2]], [0]),
            ("top-right", NSPoint(x: screen.maxX, y: screen.maxY), [items[1]], [0])
        ]
        for (name, place, items, rows) in places {
            // On a white page nothing hides the shadow.
            for backdrop in [AIChatWindowCheck.Backdrop.light, .dark, .white] {
                capsule.appearance = NSAppearance(named: backdrop.appearance)
                try await stack(items, at: place)
                let pointer = Pointer(over: capsule)
                for index in rows {
                    try await pointer.rest(on: row(index)) { PasteQueueHUDController.shared.preview.item === items[index].item }
                    try await Task.sleep(for: .milliseconds(900))
                    try await AIChatWindowCheck.picture(of: capsule, over: backdrop, to: folder.appendingPathComponent("\(name)-\(index)-\(backdrop.rawValue).png"))
                }
            }
        }
        queue.closeQueue(style: .immediate)
    }

    // MARK: - Measurement

    /// Whether the text or the picture itself is there, not only its window.
    private static func showsContent(of item: ClipboardItem, _ capsule: NSWindow) -> Bool {
        guard let content = beside(capsule)?.contentView else { return false }
        func find(_ view: NSView) -> ImageTextSelection.TextView? { view as? ImageTextSelection.TextView ?? view.subviews.lazy.compactMap(find).first }
        return item.itemType == .image ? find(content)?.pictureID == item.uniqueId : shownText(capsule)?.string.isEmpty == false
    }

    /// How long it takes from resting on a row until its content shows, and how long the main thread is busy with it.
    static func previewTimes(_ capsule: NSWindow) async throws {
        let notes = (1...400).map { "## Part \($0)\n\nSome **bold** words, a [link](https://example.com/\($0)) and `code`.\n\n- one\n- two\n" }
        let kinds: [(name: String, item: ClipboardItem)] = [
            ("short-text", makeTextItem("Shipping address line 2, One Apple Park Way")), ("text-30KB", makeTextItem(longText(lines: 400))),
            ("text-110KB", makeTextItem(longText(lines: 1_600))), ("text-1.8MB", makeTextItem(longText(lines: 24_000))),
            ("stored-text-12MB", try await stored(longText(lines: 160_000))),
            ("markdown-20KB", makeTextItem(notes.prefix(200).joined(separator: "\n"))), ("markdown-40KB", makeTextItem(notes.joined(separator: "\n"))),
            ("code-30KB", makeCodeItem(longCode(lines: 400))), ("code-1.8MB", makeCodeItem(longCode(lines: 24_000))),
            ("image", makeImageItem()), ("screenshot-20MP", try largeImage())
        ]
        let main = Busy()
        for (name, item) in kinds {
            var times: [Double] = [], busy: [Double] = []
            for _ in 0..<3 {
                try await stack([(item, false)], at: try middle())
                let pointer = Pointer(over: capsule)
                _ = main.answer()
                let start = ContinuousClock.now
                pointer.move(to: row(0))
                while !showsContent(of: item, capsule), ContinuousClock.now - start < .seconds(2) { try await Task.sleep(for: .milliseconds(1)) }
                guard showsContent(of: item, capsule) else { throw Failure(description: "\(name) does not show") }
                let time = ContinuousClock.now - start
                try await Task.sleep(for: .milliseconds(400))
                times.append(Double(time.components.attoseconds) / 1e15 + Double(time.components.seconds) * 1_000)
                busy.append(main.answer())
            }
            print(String(format: "PREVIEW_TIME %@ shows after %.0f ms (longest %.0f), the main thread works for %.1f ms at a time (first %.1f)",
                         name, times.sorted()[1], times.max() ?? 0, busy.sorted()[1], busy[0]))
        }
        queue.closeQueue(style: .immediate)
    }
}
#endif
