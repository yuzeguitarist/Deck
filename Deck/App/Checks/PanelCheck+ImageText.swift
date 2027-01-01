// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// The text of an image (DECK_MEMOPT_SCENARIO=panel). It is recognized in every language that Settings offers, whichever
// are chosen there. In the preview of the image, dragging over words selects them and ⌘C copies them, a drag from
// anywhere selects something, single words of small text in a large screenshot can be selected, and a double click beside the text enlarges
// the image.

import AppKit

extension PanelCheck {
    static func recognizeLanguages() async throws {
        let chosen = DeckUserDefaults.ocrRecognitionLanguages
        defer { DeckUserDefaults.ocrRecognitionLanguages = chosen }
        let texts = ["会议将在周五\n下午三点开始", "會議將於週五\n下午三點開始", "Meeting starts\nFriday at three", "Größere Prüfung\nfür Anfänger", "会議は金曜日\nに始まります", "회의는 금요일\n오후에 시작"]
        for languages in [chosen, [], ["en-US", "ja-JP"]] {
            DeckUserDefaults.ocrRecognitionLanguages = languages
            for text in texts {
                let data = try picture(saying: text)
                let recognized = await withCheckedContinuation { answer in
                    OCRService.shared.recognizeText(from: data) { answer.resume(returning: $0) }
                }
                let isSame = recognized?.filter { !$0.isWhitespace } == text.filter { !$0.isWhitespace }
                expect(isSame, "with \(languages) chosen, “\(text)” is read as “\(recognized ?? "nothing")”")
            }
        }
    }

    /// The preview shows the image "Invoice 4711" over "Due on Friday", which leaves its lower third empty.
    static func selectText(of image: ClipboardItem, in preview: NSWindow, _ folder: URL?) async throws {
        guard let content = preview.contentView, let view = views(of: ImageTextSelection.TextView.self, in: content).first else {
            throw Failure(description: "text in the image preview can't be selected")
        }
        guard await MemOptBenchmark.wait(20, { view.page != nil }) else { throw Failure(description: "no text found in the image preview") }
        /// A place in the image, from its top left corner, as a part of its size.
        func place(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            let frame = view.convert(view.bounds, to: nil)
            return NSPoint(x: frame.minX + frame.width * x, y: frame.maxY - frame.height * y)
        }

        for (y, words) in [(0.26, "Invoice"), (0.53, "Due on")] {
            send(.leftMouseDown, at: place(0.075, y), to: preview)
            for step in 1...10 { send(.leftMouseDragged, at: place(0.075 + 0.0225 * CGFloat(step), y), to: preview) }
            send(.leftMouseUp, at: place(0.3, y), to: preview)
            try await settle(600)
            expect(view.selectedText == words, "dragging over “\(words)” in the image selects “\(view.selectedText ?? "nothing")”")
            try await picture("image-text-\(words.prefix(3).lowercased())", of: preview, folder)
            try await press(KeyCode.c, "c", .command)
            let copied = ClipboardService.shared.pasteboard.string(forType: .string)
            expect(copied == words, "⌘C copies “\(copied ?? "no text")” instead of “\(words)” from the image")
            try await expectNewest(words, from: image)
            guard preview.isVisible, view.window != nil else { throw Failure(description: "copying text of the image closes its preview") }
        }

        try await selectFromAnywhere(in: preview, view, named: "the invoice")

        let width = view.frame.width
        for (x, y, word) in [(0.2, 0.26, "Invoice"), (0.5, 0.85, nil)] as [(CGFloat, CGFloat, String?)] {
            for count in 1...2 {
                send(.leftMouseDown, at: place(x, y), to: preview, count: count)
                send(.leftMouseUp, at: place(x, y), to: preview, count: count)
            }
            try await settle(900)
            expect(view.selectedText == word, "a double click selects “\(view.selectedText ?? "nothing")” instead of “\(word ?? "nothing")”")
            expect((view.frame.width > width * 1.5) == (word == nil), "a double click enlarges the image on a word or not beside text")
        }
    }

    /// Text copied from an image is the newest item at once and comes from the app of the image. It is removed again.
    static func expectNewest(_ text: String, from image: ClipboardItem) async throws {
        let isThere = await MemOptBenchmark.wait(2, { store.items.contains { $0.itemType == .text && $0.searchText == text } })
        guard isThere, let item = store.items.first(where: { $0.itemType == .text && $0.searchText == text }), let id = item.id else {
            expect(false, "“\(text)” copied from an image is not in the history")
            return
        }
        expect(store.items.first?.id == id, "“\(text)” copied from an image is not the newest item")
        expect(item.appName == image.appName && item.appPath == image.appPath, "“\(text)” comes from \(item.appName) and not from \(image.appName)")
        await store.deleteItemById(id: id, isUpkeep: true)
        try await settle()
    }

    private static let screenshotMargin: CGFloat = 1400

    /// A screenshot of a whole screen, whose text is tiny in the preview.
    static func selectInScreenshot(_ manager: DeckSQLManager, _ folder: URL?) async throws {
        let english = ["museum", "ticket sale", "new office", "photo contest", "garden party", "old library", "city marathon"]
        let chinese = ["会议纪要", "预算表格", "合同第三条", "图书馆开放时间", "马拉松路线图", "学校参观安排"]
        let count = 40
        let lines = (0..<count).map { row in
            row % 2 == 0
                ? "See page 42 for the details of the \(english[row / 2 % english.count]), number \(row * 7)"
                : "请在周五之前发送\(chinese[row / 2 % chinese.count])，编号 \(row * 13)"
        }
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 3456, pixelsHigh: 2234, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw Failure(description: "could not draw the screenshot") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 3456, height: 2234).fill()
        for row in 0..<count {
            NSAttributedString(string: lines[row], attributes: [.font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor.black])
                .draw(at: NSPoint(x: Self.screenshotMargin, y: 2130 - CGFloat(row) * 36))
        }
        // Noise at the lower end, so that the file is as large as that of a real screenshot and kept outside the database.
        for x in stride(from: 0, to: 3456, by: 4) {
            for y in stride(from: 0, to: 400, by: 4) {
                NSColor(red: .random(in: 0...1), green: .random(in: 0...1), blue: .random(in: 0...1), alpha: 1).setFill()
                NSRect(x: x, y: y, width: 4, height: 4).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw Failure(description: "could not save the screenshot") }
        let id = await manager.insert(item: ClipboardItem(
            pasteboardType: .png, data: png, previewData: nil, timestamp: Int64(Date().timeIntervalSince1970), appPath: "", appName: "",
            searchText: "", contentLength: png.count
        ), scheduleSemanticEmbedding: false)
        guard let item = await manager.fetchImages(below: .max, limit: 20)?.first(where: { $0.id == id }), item.blobPath != nil else {
            throw Failure(description: "the screenshot is not in the history as a file")
        }
        MainWindowController.shared.preview.show(item: item, relativeTo: panel.window)
        defer { MainWindowController.shared.preview.hide() }
        try await settle(800)
        guard let preview = NSApp.windows.first(where: { $0 !== panel.window && $0.isVisible && $0.styleMask.contains(.nonactivatingPanel) }),
              let content = preview.contentView, let view = views(of: ImageTextSelection.TextView.self, in: content).first else {
            throw Failure(description: "no preview of the screenshot")
        }
        guard await MemOptBenchmark.wait(20, { view.page != nil }) else { throw Failure(description: "no text found in the screenshot") }
        // Vision misreads a letter now and then.
        let text = view.page?.lines.map(\.text).joined().filter { !$0.isWhitespace && !$0.isPunctuation } ?? ""
        let read = lines.count { text.contains($0.filter { !$0.isWhitespace && !$0.isPunctuation }) }
        expect(read * 10 >= count * 9, "only \(read) of \(count) lines are read well in a screenshot")
        expect(view.page?.lines.allSatisfy { zip($0.text, $0.boxes).allSatisfy { $0.isWhitespace || !$1.isEmpty } } == true, "a character of a screenshot has no place")
        try await selectCharacters(in: preview, view)
        try await selectWords(["page", "42", "for", "the", "details"], after: "See ", ofEvenLinesIn: preview, view)
        try await selectFromAnywhere(in: preview, view, named: "a screenshot")
        try await picture("image-text-screenshot", of: preview, folder)
        await store.deleteItemById(id: id, isUpkeep: true)
    }

    /// Selects single characters and runs of them in the Chinese lines, whose places Vision knows one by one.
    private static func selectCharacters(in preview: NSWindow, _ view: ImageTextSelection.TextView) async throws {
        let wanted = "请在周五之前发送"
        guard let page = view.page, let line = page.lines.first(where: { $0.text.hasPrefix(wanted) }) else {
            throw Failure(description: "no Chinese line in the screenshot")
        }
        let frame = view.convert(view.bounds, to: nil)
        let height = frame.maxY - frame.height * line.box.midY
        for first in 0..<wanted.count {
            for last in Set([first, wanted.count - 1]) {
                let left = frame.minX + frame.width * (line.boxes[first].minX + line.boxes[first].width * 0.2)
                let right = frame.minX + frame.width * (line.boxes[last].maxX - line.boxes[last].width * 0.2)
                send(.leftMouseDown, at: NSPoint(x: left, y: height), to: preview)
                for step in 1...4 {
                    send(.leftMouseDragged, at: NSPoint(x: left + (right - left) * CGFloat(step) / 4, y: height + CGFloat(step) - 2), to: preview)
                }
                send(.leftMouseUp, at: NSPoint(x: right, y: height), to: preview)
                try await settle(80)
                let characters = String(wanted.dropFirst(first).prefix(last - first + 1))
                expect(view.selectedText == characters, "dragging over “\(characters)” selects “\(view.selectedText ?? "nothing")”")
            }
        }
    }

    /// Selects each word and each run of words with a hand that strays up or down on the way, where the next line is
    /// six points away.
    private static func selectWords(_ words: [String], after start: String, ofEvenLinesIn preview: NSWindow, _ view: ImageTextSelection.TextView) async throws {
        let frame = view.convert(view.bounds, to: nil)
        let scale = frame.width / 3456
        func edge(_ text: String) -> CGFloat {
            frame.minX + (screenshotMargin + (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 26)]).width) * scale
        }
        for first in words.indices {
            for last in first..<words.count {
                let wanted = words[first...last].joined(separator: " ")
                let before = start + words[..<first].map { $0 + " " }.joined()
                let row = 2 * (first + last + 1)
                let height = frame.minY + (2130 - CGFloat(row) * 36 + 15) * scale
                let (left, right) = (edge(before) + 1, edge(before + wanted) - 1)
                let drift: CGFloat = [-4, 0, 4][(first + last) % 3]
                send(.leftMouseDown, at: NSPoint(x: left, y: height), to: preview)
                for step in 1...12 {
                    let part = CGFloat(step) / 12
                    send(.leftMouseDragged, at: NSPoint(x: left + (right - left) * part, y: height + drift * part), to: preview)
                }
                send(.leftMouseUp, at: NSPoint(x: right, y: height + drift), to: preview)
                try await settle(80)
                expect(view.selectedText == wanted, "dragging along “\(wanted)” in a screenshot selects “\(view.selectedText ?? "nothing")”")
            }
        }
    }

    /// Drags as people do: from any place of the image to any other, slowly or in a flick.
    private static func selectFromAnywhere(in preview: NSWindow, _ view: ImageTextSelection.TextView, named name: String) async throws {
        let frame = view.convert(view.bounds, to: nil)
        var missed: [String] = []
        let count = 40
        for stroke in 0..<count {
            let start = NSPoint(x: .random(in: frame.minX + 1..<frame.maxX - 1), y: .random(in: frame.minY + 1..<frame.maxY - 1))
            var end = start
            while hypot(end.x - start.x, end.y - start.y) < 60 {
                end = NSPoint(x: .random(in: frame.minX + 1..<frame.maxX - 1), y: .random(in: frame.minY + 1..<frame.maxY - 1))
            }
            let steps = [3, 12][stroke % 2]
            send(.leftMouseDown, at: start, to: preview)
            for step in 1...steps {
                let part = CGFloat(step) / CGFloat(steps)
                send(.leftMouseDragged, at: NSPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part), to: preview)
            }
            send(.leftMouseUp, at: end, to: preview)
            try await settle(80)
            if view.selectedText == nil { missed.append("\(start) to \(end)") }
        }
        expect(missed.isEmpty, "\(missed.count) of \(count) drags select nothing in \(name): \(missed.prefix(3))")
        try await settle(700)
    }

    private static func send(_ type: NSEvent.EventType, at place: NSPoint, to window: NSWindow, count: Int = 1) {
        guard let event = NSEvent.mouseEvent(
            with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1
        ) else { return }
        NSApp.postEvent(event, atStart: false)
    }
}
#endif
