// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import DeckSync

// What is copied on the phone is what the Mac pastes next, unless something was copied later on the Mac.
extension CloudSyncCheck {
    private var service: ClipboardService { .shared }
    private var clipboardText: String? { service.pasteboard.string(forType: .string) }

    private func macCopies(_ text: String, marked marker: String? = nil) {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if let marker { item.setData(Data(), forType: NSPasteboard.PasteboardType(marker)) }
        service.pasteboard.clearContents()
        service.pasteboard.writeObjects([item])
    }

    @discardableResult
    private func phoneCopies(_ text: String, used: Date) async throws -> String {
        let id = Self.id(text)
        try await phoneCopies(id, .init(kind: .text, type: "public.utf8-plain-text", text: text, device: "phone"), used: used)
        return id
    }

    private func phoneCopies(_ id: String, _ content: Clip.Content, used: Date) async throws {
        try await phone.edit { try $0.write(Clip(id: id, content: content, used: used), copied: true) }
    }

    /// A moment after everything so far. Clips count whole milliseconds.
    private func later() async throws -> Date {
        try await Task.sleep(for: .milliseconds(2))
        return Date()
    }

    /// Syncs, and lets Deck decide about what came before it looks at the clipboard.
    private func expectUntouched(_ problem: String) async throws {
        let count = service.pasteboard.changeCount
        try await settle()
        try await eventually("Deck decides about what came") { self.service.received == nil || self.service.universalClipboardFetch?.state == .underWay }
        try await expect(service.pasteboard.changeCount == count, "\(problem): the clipboard has \(clipboardText ?? "nothing")")
    }

    func clipboard() async throws {
        macCopies("first on the Mac")
        await service.checkForChanges()
        let id = try await phoneCopies("then on the phone", used: later())
        try await settle()
        try await eventually("the Mac pastes what was copied on the phone") { self.clipboardText == "then on the phone" }
        let record = try await database.historyRecords([id]).first
        await service.checkForChanges()
        try await settle()
        try await expect(try await row(id)?.timestamp == record?.timestamp && record?.appName == "Deck iOS", "the Mac recorded the copy of the phone as its own")

        try await phone.edit {
            try $0.rename(DocumentKey(.clip, id), to: "Named on the phone")
            try $0.move(DocumentKey(.clip, id), to: "work")
        }
        try await expectUntouched("a name and a tag count as a copy")

        try await olderCopies()
        try await usedAgain()
        try await laterFormats()
        try await comingBack()
        try await dataOfCopies()
        try await besideUniversalClipboard()
        try await whileDeckWaits()
        try await expectQuiet("after the clipboard")
    }

    /// Copies arrive in any order, and only the last one counts.
    private func olderCopies() async throws {
        let start = try await later()
        try await phoneCopies("second of two", used: start)
        try await settle()
        try await eventually("the second copy is on the clipboard") { self.clipboardText == "second of two" }
        let first = try await phoneCopies("first of two", used: start.addingTimeInterval(-0.4))
        try await expectUntouched("a copy that arrived late replaced a later one")
        try await expect(try await row(first) != nil, "a copy that arrived late is not in the history")

        macCopies("last on the Mac")
        await service.checkForChanges()
        try await phoneCopies("before the one on the Mac", used: start)
        try await expectUntouched("an older copy of the phone replaced a later one of the Mac")

        // Nothing of this one is in the history, and the clipboard still keeps it.
        macCopies("a password", marked: "org.nspasteboard.ConcealedType")
        await service.checkForChanges()
        try await phoneCopies("before the password", used: start)
        try await expectUntouched("an older copy of the phone replaced a password")

        // Deck has not looked at this one.
        let before = Date()
        macCopies("not seen yet")
        try await phoneCopies("just before it", used: before)
        try await expectUntouched("a copy of the phone replaced one of the Mac that Deck had not seen")
        try await eventually("the unseen copy is in the history") { try await self.row(Self.id("not seen yet")) != nil }
    }

    private func usedAgain() async throws {
        let id = Self.id("from the Mac")
        // The history counts whole seconds.
        let last = try await row(id)?.timestamp ?? 0
        try await eventually("the second of its last use is over") { Int64(Date().timeIntervalSince1970) > last }
        let used = try await later()
        try await phone.edit { try $0.use(DocumentKey(.clip, id), at: used) }
        try await settle()
        try await eventually("an older clip that was copied again on the phone is on the clipboard") { self.clipboardText == "from the Mac" }
    }

    /// The text can be pasted at once, and its other formats once they are here.
    private func laterFormats() async throws {
        let html = Data("<b>formats</b>".utf8)
        let payload = ClipPayload(data: Data("formats".utf8), archive: try PropertyListSerialization.data(
            fromPropertyList: ["entries": [["type": "public.utf8-plain-text"], ["type": "public.html", "data": html]]], format: .binary, options: 0))
        let id = ClipboardRepresentations.uniqueID(primaryData: payload.data, archive: payload.archive)
        try await phoneCopies(
            id, .init(kind: .text, type: "public.utf8-plain-text", text: "formats", blob: .init(size: payload.blob.count)), used: later())
        try await exchange()
        await runHistory()
        try await eventually("a text can be pasted before its formats are here") { self.clipboardText == "formats" }
        await cloud.put(payload.blob, for: id)
        try await eventually("the formats of a text are on the clipboard", seconds: 8) { self.service.pasteboard.data(forType: .html) == html }
        try await expect(clipboardText == "formats", "the text is gone from the clipboard once its formats came")
    }

    /// The phone took a copy of the Mac from Universal Clipboard and saved its text.
    private func comingBack() async throws {
        let item = NSPasteboardItem()
        item.setString("from the Mac and back", forType: .string)
        item.setData(Data("<b>from the Mac and back</b>".utf8), forType: .html)
        service.pasteboard.clearContents()
        service.pasteboard.writeObjects([item])
        await service.checkForChanges()
        try await phoneCopies("from the Mac and back", used: later())
        try await expectUntouched("a copy of the Mac lost its formats when it came back from the phone")
    }

    /// Long texts, files and pictures, whose data comes after the clip.
    private func dataOfCopies() async throws {
        let long = Data(String(repeating: "long 文本 ", count: 20_000).utf8)
        await cloud.put(long, for: long.sha256Hex)
        let text = String(decoding: long, as: UTF8.self)
        try await phoneCopies(
            long.sha256Hex,
            .init(kind: .text, type: "public.utf8-plain-text", text: ClipText(text).inline, length: text.count, blob: .init(size: long.count)),
            used: later())
        try await settle()
        try await eventually("all of a long text is on the clipboard", seconds: 8) { self.clipboardText == text }

        let file = Data("a small document".utf8)
        await cloud.put(file, for: file.sha256Hex)
        try await phoneCopies(
            file.sha256Hex,
            .init(kind: .file, type: "com.adobe.pdf", text: "Small.pdf", length: file.count, blob: .init(size: file.count, name: "Small.pdf")),
            used: later())
        try await settle()
        try await eventually("a file of the phone is on the clipboard", seconds: 8) {
            let files = self.service.pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            return try files?.count == 1 && files?.first?.lastPathComponent == "Small.pdf" && Data(contentsOf: files![0]) == file
        }

        let picture = Self.png(side: 40)
        try await phoneCopies(
            picture.sha256Hex, .init(kind: .image, type: "public.png", text: "", length: picture.count, blob: .init(size: picture.count)),
            used: later())
        try await expectUntouched("a picture without its data changed the clipboard")
        await cloud.put(picture, for: picture.sha256Hex)
        try await eventually("a picture of the phone is on the clipboard", seconds: 8) { self.service.pasteboard.data(forType: .png) == picture }
    }

    /// Universal Clipboard and Deck bring the same copy, in either order.
    private func besideUniversalClipboard() async throws {
        func arrives(_ text: String) {
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            item.setData(Data([1]), forType: .universalClipboard)
            service.pasteboard.clearContents()
            service.pasteboard.writeObjects([item])
        }
        let copied = Date()
        arrives("by both, Apple first")
        await service.checkForChanges()
        try await phoneCopies("by both, Apple first", used: copied)
        try await expectUntouched("Deck replaced what Universal Clipboard had brought")
        try await expect(service.pasteboard.types?.contains(.universalClipboard) == true, "the clipboard of the other device is gone")

        try await phoneCopies("by both, Deck first", used: later())
        try await settle()
        try await eventually("Deck brings a copy before Universal Clipboard does") { self.clipboardText == "by both, Deck first" }
        arrives("by both, Deck first")
        await service.checkForChanges()
        try await expectUntouched("Deck wrote a copy again that Universal Clipboard had brought")
        for text in ["by both, Apple first", "by both, Deck first"] {
            try await expect(try await historyTexts().filter { $0 == text }.count == 1, "a copy that came twice is in the history twice")
        }
    }

    private func whileDeckWaits() async throws {
        // Another thread waits for the clipboard of a device, and whoever touches the clipboard waits too.
        service.universalClipboardFetch = (service.pasteboard.changeCount, .underWay)
        try await phoneCopies("while another device is asked", used: later())
        try await expectUntouched("the clipboard was written while another device was asked for it")
        service.universalClipboardFetch = nil
        await service.checkForChanges()
        try await eventually("the copy is there after the wait") { self.clipboardText == "while another device is asked" }

        service.isPaused = true
        try await phoneCopies("while recording is paused", used: later())
        try await expectUntouched("the clipboard was written while recording is paused")
        service.isPaused = false
        await service.checkForChanges()
        try await expectUntouched("what came during the pause was written after it")
    }
}
#endif
