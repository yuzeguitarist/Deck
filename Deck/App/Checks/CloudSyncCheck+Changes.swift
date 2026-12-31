// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import DeckSync
import Foundation
@preconcurrency import SQLite

extension CloudSyncCheck {
    func restoringExistingClips() async throws {
        struct Backup: Encodable {
            let version = DataExportService.Archive.version
            let exportDate = Date()
            let items: [DataExportService.ExportItem]
        }
        func entry(_ text: String, title: String? = nil, tag: Int = -1, temporary: Bool = false) -> DataExportService.ExportItem {
            .init(
                uniqueId: Self.id(text), type: PasteboardType.string.rawValue, itemType: ClipItemType.text.rawValue,
                data: Data(text.utf8), previewData: nil, representationData: nil, timestamp: now,
                appPath: "", appName: "Notes", customTitle: title, sourceAnchor: nil, searchText: text,
                contentLength: text.utf16.count, tagId: tag, isTemporary: temporary, receivedFromLAN: false, isLargeBlob: false
            )
        }
        guard let work = DeckUserDefaults.tagIdentities.local(for: "work") else { throw Failure(description: "missing work tag") }
        let changed = try await save("restored title", age: 6, title: "Before", tagId: work)
        let hidden = try await save("restored privacy", age: 6)
        let kept = try await save("restored star", age: 6, title: "Keep me", tagId: DeckTag.importantTagId)
        try await settle()
        try await expect(try await phoneClip(changed)?.title == "Before", "missing original title")
        try await expect(try await phoneClip(hidden) != nil, "missing original public clip")
        guard let oldID = try await row(kept)?.id else { throw Failure(description: "missing original row") }
        func indexedID() async throws -> Int64? {
            try await database.syncWork {
                try $0.scalar("SELECT rowid FROM ClipboardHistory_fts WHERE ClipboardHistory_fts MATCH ?", "\"restored star\"") as? Int64
            }
        }
        try await expect(try await indexedID() == oldID, "the previous row was missing from search")
        try await eventually("the previous row has a semantic index entry") {
            try await self.database.syncWork {
                try $0.scalar("SELECT 1 FROM ClipboardHistory_embedding WHERE id = ?", oldID) as? Int64 == 1
            }
        }
        let url = URL(fileURLWithPath: database.getStorageDirectory()).appendingPathComponent("restore.json")
        defer { try? FileManager.default.removeItem(at: url) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(Backup(items: [
            entry("restored title", title: "After", tag: DeckTag.importantTagId),
            entry("restored privacy", temporary: true),
            entry("restored star", temporary: true)
        ])).write(to: url)
        _ = try await database.importArchive(from: url)
        let pending = try await outbox()
        try await expect(!pending.contains { $0.operation == .delete }, "a restored row recorded a deletion")
        try await expect(!pending.contains { $0.uniqueId == kept && [.tag, .title, .share].contains($0.operation) },
                         "the inherited title, tag or privacy changed")
        try await expect(try await row(kept)?.isTemporary == false, "an inherited Important tag allowed a temporary row")
        guard let newID = try await row(kept)?.id else { throw Failure(description: "missing restored row") }
        try await expect(try await indexedID() == newID, "search kept the previous row number after restore")
        try await expect(try await database.syncWork { db in
            try db.scalar("""
                SELECT NOT EXISTS (SELECT 1 FROM ClipboardHistory_embedding WHERE id = ?)
                   AND NOT EXISTS (SELECT 1 FROM SyncOriginals WHERE history_id = ?)
                """, oldID, oldID) as? Int64 == 1
        }, "a restored row left stale embedding or original records")
        try await settle()
        try await expect(try await phoneClip(changed)?.title == "After", "the restored title did not replace the old title")
        try await expect(try await phoneClip(changed)?.tag == Tag.important, "the restored tag did not replace the old tag")
        try await expect(try await phoneClip(hidden) == nil, "a restored private clip remained on the phone")
        try await expect(try await phoneClip(kept)?.title == "Keep me", "a restored Important clip became private")
    }

    func reassignedTag() async throws {
        let id = try await phoneCopies("moved before the old tag disappeared")
        try await phone.edit {
            try $0.write(Tag(id: "old", name: "Old", color: 2, position: 2))
            try $0.move(DocumentKey(.clip, id), to: "old")
        }
        try await settle()
        try await expect(try await row(id)?.tagId == DeckUserDefaults.tagIdentities.local(for: "old"), "the first tag never arrived")
        try await phone.edit {
            try $0.move(DocumentKey(.clip, id), to: "work")
            try $0.delete(DocumentKey(.tag, "old"))
        }
        try await settle()
        try await settle()
        try await expect(try await row(id)?.tagId == DeckUserDefaults.tagIdentities.local(for: "work"), "deleting the old tag lost the new tag on the Mac")
        try await expect(try await phoneClip(id)?.tag == "work", "cleaning up the old tag erased the phone's move")
    }

    func revisedOriginal() async throws {
        // A picture copied as a Finder file keeps the identity of its path when the contents change.
        let id = Self.id("/photos/photo.png")
        func send(_ bytes: Data, at time: Int64) async throws {
            let blob = Clip.Blob(size: bytes.count, name: "photo.png", digest: try Original.data(bytes).digest())
            let image = Clip(id: id, content: .init(kind: .image, type: "public.png", text: "", blob: blob, device: "phone"),
                             used: Date(timeIntervalSince1970: TimeInterval(time)))
            await cloud.put(bytes, for: id)
            try await phone.edit { try $0.write(image, copied: true) }
            try await settle()
            try await eventually("all image data arrived") { try await self.database.syncWaiting().isEmpty }
            await runHistory()
        }
        let first = Self.png(side: 64)
        let second = Self.png(side: 80)
        try await send(first, at: now - 1)
        try await expect(try await database.historyPayload(id)?.data == first, "the first picture did not arrive")
        guard let original = try await row(id) else { throw Failure(description: "the first picture is missing") }
        try await expect(store.items.first { $0.uniqueId == id }?.resolvedData() == first, "the panel did not show the first picture")
        try await send(second, at: now)
        try await expect(try await row(id)?.id == original.id, "a new version of a picture lost its row")
        try await expect(try await database.historyPayload(id)?.data == second, "a picture copied again still has its first contents")
        try await expect(store.items.first { $0.uniqueId == id }?.resolvedData() == second, "the panel still shows the first picture")
        let requests = await cloud.blobRequests
        try await phone.edit { try $0.rename(DocumentKey(.clip, id), to: "Family") }
        try await settle()
        try await expect(try await row(id)?.title == "Family", "the picture did not get its new name")
        try await expect(await cloud.blobRequests == requests, "renaming a picture fetched its data again")
    }

    func sharedHistory() async throws {
        func checkPages(_ operation: String) async throws {
            let expected = try await historyRecords().map(\.uniqueId)
            for _ in 0...expected.count where store.hasMoreData {
                store.loadNextPage()
                try await eventually("the next page loaded") { !self.store.isLoading }
            }
            try await expect(store.items.map(\.uniqueId) == expected, "\(operation) left \(store.items.count) rows instead of \(expected.count) in history order")
        }
        for offset in 1...Const.pageSize * 2 { try await save("local \(offset)", age: Int64(offset)) }
        try await openPanel()
        try await checkPages("initial loading")
        let live = clip("live copy", age: 0)
        store.insertItem(live)
        try await eventually("a live copy is shown") { self.store.items.first?.uniqueId == live.uniqueId }
        try await checkPages("live insertion")
        try await openPanel()
        try await checkPages("reloading")
        let shared = clip("older shared item", age: Int64(Const.pageSize * 3))
        await store.receiveGroup(.init(name: "Household", colorHex: "2", role: nil), items: [shared])
        try await checkPages("receiving an older group")

        try await openPanel()
        if store.items.count <= Const.pageSize {
            store.loadNextPage()
            try await eventually("the first regular page loaded") { !self.store.isLoading }
        }
        guard store.hasMoreData, store.items.count > Const.pageSize else { throw Failure(description: "missing overlapping page fixture") }
        let overlapping = clip("overlapping capture", age: -1)
        // Hold the independent reader while the writer commits a capture and reorders the list.
        let reader = database.dbReadQueue
        reader.suspend()
        do {
            defer { reader.resume() }
            store.loadNextPage()
            store.insertItem(overlapping)
            try await eventually("a capture was published while an older page was pending") {
                self.store.items.first?.uniqueId == overlapping.uniqueId
            }
        }
        try await eventually("the interrupted page loaded") { !self.store.isLoading }
        try await checkPages("an overlapping live capture")

        let panel = DeckViewModel.shared
        let tag = panel.tagForReceivedItem(.init(name: "Incoming LAN", colorHex: "3", role: nil))
        let incoming = clip("directly tagged", age: 0, tagId: tag.id)
        incoming.receivedFromLAN = true
        store.insertItem(incoming)
        try await eventually("the received item is saved with its tag") { try await self.row(incoming.uniqueId)?.tagId == tag.id }
        try await expect(panel.tags.contains(tag), "the received tag is missing from the tab bar")
        panel.addTag(name: "New local", color: DeckTag.colorPalette[1])
        try await expect(DeckUserDefaults.userTags.contains(tag), "a local edit removed the received tag")
        try await expect(DeckTag.sharedMetadata(for: incoming)?.name == tag.name, "a received tag cannot be sent back")
        let starred = clip("starred", age: 0, tagId: DeckTag.importantTagId)
        let important = DeckTag.systemTags.first { $0.isImportant }
        let metadata = DeckTag.sharedMetadata(for: starred)
        try await expect(metadata?.name == important?.name && metadata?.colorHex == important?.colorHex, "sharing a clip dropped Important")
        try await expect(DeckTag.sharedMetadata(for: live) == nil, "an untagged clip received a tag during sharing")

        guard let important else { throw Failure(description: "Important is missing") }
        let personal = panel.tagForReceivedItem(.init(name: important.name, colorHex: "1", role: nil))
        try await expect(!personal.isSystem && personal.colorIndex == 1, "a personal tag with the same name became Important")
        try await expect(panel.tagForReceivedItem(.init(name: important.name, colorHex: important.colorHex, role: nil)) == important, "Important became a personal tag")
        try await expect(panel.tagForReceivedItem(.init(name: personal.name, colorHex: personal.colorHex, role: nil)) == personal, "a repeated share created a duplicate tag")

        // A rule and the next incoming tag can arrive in the same main actor turn.
        SmartRuleService.shared.applyActions([.addTag("From a rule")], to: incoming)
        let next = panel.tagForReceivedItem(.init(name: "Next transfer", colorHex: "3", role: nil))
        try await eventually("the rule gave the item a different tag") {
            guard let changed = try await self.row(incoming.uniqueId) else { return false }
            return changed.tagId != tag.id
        }
        let assigned = try await row(incoming.uniqueId)?.tagId
        let ruleTag = DeckUserDefaults.userTags.first { $0.id == assigned }
        try await expect(ruleTag?.name == "From a rule" && assigned != next.id, "the next transfer took the tag assigned by a rule")
        try await expandingHistory(tag: next.id)
    }
}
#endif
