// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// iCloud sync check for isolated debug runs (DECK_MEMOPT_SCENARIO=cloud-sync).
// Takes the real history database with its triggers, a replica for this Mac and one for a phone, and an
// iCloud in memory through what a person does on both. Fails when one side does not get what the
// other did, when upkeep of this Mac reaches the phone, when a change comes back as an echo, or when
// doing a step twice makes a difference. The preferences are put back when the run ends.
// DECK_MEMOPT_RUN=measure prints what a large history costs instead.

import AppKit
import DeckSync
import os
import SQLite

@MainActor
final class CloudSyncCheck {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func run() async throws {
        guard DeckUserDefaults.userTags.isEmpty else {
            throw Failure(description: "the run changes tags; use a bundle identifier of its own")
        }
        let domain = Bundle.main.bundleIdentifier ?? ""
        let savedPreferences = UserDefaults.standard.persistentDomain(forName: domain)
        defer {
            UserDefaults.standard.setPersistentDomain(savedPreferences ?? [:], forName: domain)
            CFPreferencesAppSynchronize(domain as CFString)
        }
        let check = try await CloudSyncCheck()
        if MemOptIsolation.active?.run == "measure" { return try await check.measure() }
        try await check.joining()
        try await check.cloudSources()
        try await check.copying()
        try await check.editing()
        try await check.deleting()
        try await check.undoDeletion()
        try await check.upkeep()
        try await check.privateClips()
        try await check.receiving()
        try await check.tags()
        try await check.dataOfClips()
        try await check.files()
        try await check.bothAtOnce()
        try await check.replays()
        try await check.goneRecords()
        try await check.historicalSourceIcons()
        try await check.clearing()
        try await check.clearingWithAClockAhead()
        try await check.clearingWhileTheReplicaMovesOn()
        try await check.clearingBeforeJoining()
        try await check.stoppingWhileWriting()
        try await check.protection()
        try await check.nearby()
        guard check.problems.isEmpty else {
            for problem in check.problems { print("CLOUD_SYNC_PROBLEM \(problem)") }
            throw Failure(description: "\(check.problems.count) problems")
        }
        print("CLOUD_SYNC_CHECKS \(check.checks)")
    }

    let store = DeckDataStore.shared
    let database = DeckSQLManager.shared
    let cloud = StandInCloud()
    let phone: Replica
    private let file: ReplicaFile
    private let mac: Replica
    let history: HistoryLink
    let now = Int64(Date().timeIntervalSince1970)
    private var checks = 0
    private var problems: [String] = []

    private init() async throws {
        phone = try Replica(path: ":memory:", device: 2)
        file = ReplicaFile(directory: database.getStorageDirectory())
        mac = try await file.open(device: 1, isProtected: false) { _ in }
        let identity = try await ReplicaFile.identity(of: mac)
        history = HistoryLink(replica: mac, identity: identity, device: "mac", remoteBlobs: cloud)
    }

    // MARK: Steps

    private func joining() async throws {
        try await expect(try await triggers() == 0, "there are triggers although sync is off")
        let text = try await save("from the Mac", age: 50)
        let shared = try await save("on both devices", age: 40, title: "named on the Mac")
        try await save("temporary", age: 30, isTemporary: true)
        try await save("sensitive", age: 30, tagId: HistoryRecord.sensitiveTagId)
        try await save("unsupported", age: 30, type: .deckUnsupported)
        try await save("/private/etc/hosts", age: 30, type: .fileURL, itemType: .file)
        try await expect(try await outbox().isEmpty, "something is recorded although sync is off")
        DeckViewModel.shared.addTag(name: "Work", color: DeckTag.colorPalette[4])

        // Simulate a phone clip saved before Deck supplied a source for it.
        let old = try await phoneCopies("an old one from the phone", age: 45)
        try await save("an old one from the phone", age: 45)
        try await database.syncWork { db in
            _ = try db.run("UPDATE ClipboardHistory SET app_name = '', app_path = '' WHERE unique_id IN (?, ?)", old, text)
        }
        try await phoneCopies("on both devices", age: 20)
        try await phone.edit { try $0.write(Tag(id: "work", name: "work", color: 7, position: 1)) }
        try await phone.edit { try $0.move(DocumentKey(.clip, Self.id("an old one from the phone")), to: "work") }

        database.startSyncRecording {}
        try await openPanel()
        await runHistory()
        try await expect(try await mac.documents(.clip).isEmpty, "the history was sent before the first look at iCloud")
        try await exchange()
        try await history.join()
        try await settle()

        try await expect(try await phoneClips() == ["from the Mac", "on both devices", "an old one from the phone"], "the phone has \(try await phoneClips())")
        try await expect(try await phoneClip(text)?.content.kind == .text, "the kind of a text is wrong")
        try await expect(try await phoneClip(shared)?.title == "named on the Mac", "the name was lost when the devices met")
        try await expect(try await row(shared)?.title == "named on the Mac", "the name on the Mac was lost when the devices met")
        try await expect(try await row(shared)?.timestamp == now - 20, "the later use of a clip does not count")
        let names = ["on both devices", "/private/etc/hosts", "unsupported", "sensitive", "temporary", "an old one from the phone", "from the Mac"]
        try await expect(try await historyTexts() == names, "the history is \(try await historyTexts())")
        try await expect(store.items.map(\.searchText) == names, "the open panel shows \(store.items.map(\.searchText))")
        try await lateDeviceSource(old: old, shared: shared, text: text)
        try await expect(DeckUserDefaults.userTags.map(\.name) == ["work"], "tags of one name did not become one")
        try await expect(try await row(Self.id("an old one from the phone"))?.tagId == DeckUserDefaults.userTags.first?.id, "the tag of a clip from the phone is wrong")
        try await expect(try await database.syncPlace().isComplete, "the history was not read to its end")
        try await expectQuiet("after joining")
    }

    private func copying() async throws {
        let item = clip("copied now", age: 10)
        store.insertItem(item)
        try await eventually("the new clip is in the outbox") { try await self.outbox().map(\.operation) == [.copy] }
        try await settle()
        try await expect(try await phoneClips().contains("copied now"), "a new clip did not reach the phone")
        try await expect(store.items.first?.searchText == "copied now", "the new clip is not first in the panel")

        let before = try await content(item.uniqueId)
        if let stamp = before?.stamp {
            let icon = try await phone.document(DocumentKey(.clip, item.uniqueId))?[ClipEdit.sourceIconField]
            let header = Data("\(stamp.time)-\(stamp.device)\n".utf8)
            try await expect(icon?.starts(with: header + [0x89, 0x50, 0x4e, 0x47]) == true, "the source icon did not accompany its content")
        }
        try await save("copied now", age: 5)
        try await expect(Set(try await outbox().map(\.operation)) == [.copy, .use], "a second copy is recorded as \(try await outbox().map(\.operation))")
        try await settle()
        try await expect(try await phoneClip(item.uniqueId)?.used == Date(timeIntervalSince1970: TimeInterval(now - 5)), "a second copy did not move the clip")
        try await expect(try await content(item.uniqueId)?.stamp != before?.stamp, "a second copy would lose against a delete")

        let copied = try await content(item.uniqueId)
        guard let shown = store.items.first(where: { $0.uniqueId == Self.id("from the Mac") }) else { throw Failure(description: "a clip is missing") }
        let untouched = try await content(shown.uniqueId)
        store.recordPaste(shown)
        try await eventually("pasting is in the outbox") { try await self.outbox().map(\.operation) == [.use] }
        try await settle()
        try await expect(try await phoneClip(shown.uniqueId).map { $0.used.timeIntervalSince1970 >= TimeInterval(self.now) } == true, "pasting did not move the clip")
        try await expect(try await content(shown.uniqueId) == untouched, "pasting counts as copying")
        try await expect(try await content(item.uniqueId) == copied, "another clip changed")
        try await expectQuiet("after copying")
    }

    private func editing() async throws {
        let id = try await save("edited", age: 10)
        try await settle()
        await store.loadInitialData()
        guard let rowID = try await row(id)?.id, let work = DeckUserDefaults.userTags.first else { throw Failure(description: "a clip or a tag is missing") }
        store.updateItemCustomTitle(itemId: rowID, customTitle: "A name")
        store.updateItemTag(itemId: rowID, tagId: work.id)
        try await eventually("name and tag are in the outbox") { Set(try await self.outbox().map(\.operation)) == [.title, .tag] }
        try await settle()
        try await expect(try await phoneClip(id)?.title == "A name", "a name did not reach the phone")
        try await expect(try await phoneClip(id)?.tag == "work", "a tag did not reach the phone")

        store.updateItemCustomTitle(itemId: rowID, customTitle: nil)
        store.updateItemTag(itemId: rowID, tagId: DeckTag.importantTagId)
        try await eventually("name and tag are in the outbox") { Set(try await self.outbox().map(\.operation)) == [.title, .tag] }
        try await settle()
        try await expect(try await phoneClip(id)?.title == "", "a name that was taken back is still on the phone")
        try await expect(try await phoneClip(id)?.tag == Tag.important, "the important tag has another id")
        try await editingText(tag: work)

        let image = try await save(picture: Self.png(side: 64), age: 12)
        try await settle()
        let found = await database.updateSearchText(id: try await row(image)?.id ?? 0, searchText: "text in a picture")
        try await expect(found, "text of a picture was not stored")
        try await settle()
        try await expect(try await phoneClip(image)?.recognized == "text in a picture", "text of a picture did not reach the phone")

        // Text that the phone found in a picture is searched by its meaning too.
        let sign = try await save(picture: Self.png(side: 65), age: 12)
        try await settle()
        guard let signRow = try await row(sign)?.id else { throw Failure(description: "a picture is missing") }
        // What semantic search keeps of a picture without text.
        database.storeSemanticEmbeddingSkipMarker(id: signRow, normalizedText: "", reason: "empty")
        try await phone.edit { try $0.set(DocumentKey(.clip, sign), Clip.Field.recognized, to: Data("a sign by the road".utf8)) }
        try await settle()
        try await expect(try await row(sign)?.recognized == "a sign by the road", "text that the phone found in a picture did not arrive")
        let hash = SemanticSearchService.semanticTextHash("a sign by the road")
        try await eventually("semantic search reads the text that the phone found in a picture") {
            try await self.database.syncWork { try $0.scalar("SELECT text_hash FROM ClipboardHistory_embedding WHERE id = ?", signRow) as? String } == hash
        }
        try await expectQuiet("after editing")
    }

    private func deleting() async throws {
        let (first, second, kept) = (try await save("deleted", age: 8), try await save("deleted by id", age: 8), try await save("kept", age: 8))
        try await settle()
        await store.loadInitialData()
        guard let item = store.items.first(where: { $0.uniqueId == first }) else { throw Failure(description: "a clip is missing") }
        store.deleteItem(item)
        let isDeleted = await store.deleteItemByUniqueId(second)
        try await expect(isDeleted, "a clip was not deleted")
        try await eventually("deletes are in the outbox") { try await self.outbox().map(\.operation) == [.delete, .delete] }
        try await settle()
        try await expect(try await phone.document(DocumentKey(.clip, first))?.isAlive == false, "a delete did not reach the phone")
        try await expect(try await phone.document(DocumentKey(.clip, second))?.isAlive == false, "a delete by id did not reach the phone")
        try await expect(try await phoneClip(kept) != nil, "a clip that was not deleted is gone")

        try await save("deleted", age: 0)
        try await settle()
        try await expect(try await phoneClip(first) != nil, "a clip that was copied again after a delete is not back")
        try await expectQuiet("after deleting")
    }

    /// What this Mac removes by itself stays on the phone.
    private func upkeep() async throws {
        let old = try await save("too old", age: 40 * 86_400)
        let automatic = try await save("deleted by a rule", age: 5)
        let missing = try await save("whose file is missing", age: 5)
        let optimized = try await save("removed by optimizing", age: 5)
        try await settle()
        await store.loadInitialData()

        DeckUserDefaults.historyRetentionDays = 30
        store.clearExpiredData()
        try await eventually("the old clip is gone") { try await self.row(old) == nil }
        await store.deleteItemById(id: try await row(automatic)?.id ?? 0, isUpkeep: true)
        let place = try await database.syncPlace()
        let source = SyncSource(name: "Deck iOS", path: SyncSource.devicePath)
        let repair = DeckSQLManager.SyncWrite(uniqueId: automatic, action: .update(SyncRowUpdate(source: source)), waits: nil)
        _ = try await database.applySync([repair], from: place, to: place.sequence)
        try await expect(try await !database.syncWaiting().contains(automatic), "source repair queued a deleted clip for receipt")
        if let item = store.items.first(where: { $0.uniqueId == missing }) { store.markMissingFileItem(item) }
        store.purgeMissingFileItems()
        try await eventually("the clip without a file is gone") { try await self.row(missing) == nil }
        guard let lease = await BlobStorage.acquireStagingLease(), let optimizedRow = try await row(optimized)?.id else { throw Failure(description: "a clip is missing") }
        let removed = await database.deleteMaintenanceBatch(
            ids: [optimizedRow], repairIds: [optimizedRow], retentionCutoff: nil, snapshotBlobs: [], lease: lease) {}
        try await expect(removed == 1, "optimizing removed \(removed ?? -1) clips")
        withExtendedLifetime(lease) {}

        try await expect(try await outbox().isEmpty, "upkeep is in the outbox: \(try await outbox())")
        try await settle()
        for id in [old, automatic, missing, optimized] {
            try await expect(try await row(id) == nil, "a clip that this Mac removed is back")
            try await expect(try await phoneClip(id) != nil, "upkeep deleted a clip on the phone")
        }

        try await phone.edit { try $0.rename(DocumentKey(.clip, old), to: "still too old") }
        try await settle()
        try await expect(try await row(old) == nil, "a clip that is too old came back")
        try await phone.edit { try $0.use(DocumentKey(.clip, old), at: Date()) }
        try await settle()
        try await expect(try await row(old)?.title == "still too old", "a clip that was used on the phone did not come back")
        DeckUserDefaults.historyRetentionDays = 0

        // iCloud also tells the Mac what it has sent itself, here after upkeep took the clip.
        let echoed = try await save("sent and then deleted by a rule", age: 5)
        await runHistory()
        try await cloud.exchange(with: mac)
        await store.deleteItemById(id: try await row(echoed)?.id ?? 0, isUpkeep: true)
        try await settle()
        try await expect(try await row(echoed) == nil, "a clip that this Mac removed came back with its own record")
        try await expect(try await phoneClip(echoed) != nil, "the clip did not reach the phone")
        try await expectQuiet("after upkeep")
    }

    private func privateClips() async throws {
        let id = try await save("becomes temporary", age: 4)
        let secret = try await save("becomes sensitive", age: 4)
        try await settle()
        let (rowID, secretRow) = (try await row(id)?.id ?? 0, try await row(secret)?.id ?? 0)
        await database.updateItemTemporary(id: rowID, isTemporary: true)
        await database.updateItemTag(id: secretRow, tagId: HistoryRecord.sensitiveTagId)
        try await settle()
        for id in [id, secret] {
            try await expect(try await phoneClip(id) == nil, "a clip that became private is still on the phone")
            try await expect(try await row(id) != nil, "a clip that became private is gone on the Mac")
        }
        await database.updateItemTemporary(id: rowID, isTemporary: false)
        try await settle()
        try await expect(try await phoneClip(id) != nil, "a clip that is no longer temporary is not on the phone")

        // It becomes private and is deleted before anything is sent.
        let quick = try await save("becomes sensitive and goes", age: 4)
        try await settle()
        await database.updateItemTag(id: try await row(quick)?.id ?? 0, tagId: HistoryRecord.sensitiveTagId)
        let isGone = await store.deleteItemByUniqueId(quick)
        try await expect(isGone, "the sensitive clip was not deleted")
        try await settle()
        try await expect(try await phoneClip(quick) == nil, "a clip that became private and was deleted is still on the phone")

        // The phone copies the same thing while it is temporary here, and the Mac consumes its own.
        try await phoneCopies("becomes sensitive", age: 1)
        await database.updateItemTemporary(id: secretRow, isTemporary: true)
        try await settle()
        let isDeleted = await store.deleteItemByUniqueId(secret)
        try await expect(isDeleted, "the private clip was not deleted")
        try await settle()
        try await expect(try await phoneClip(secret) != nil, "deleting a private clip deleted the one of the phone")
        try await expectQuiet("after private clips")
    }

    private func receiving() async throws {
        await store.loadInitialData()
        let pasteboard = NSPasteboard.general.changeCount
        let neighbours = store.items
        guard neighbours.count > 4 else { throw Failure(description: "the panel is too empty") }
        let place = neighbours[3].timestamp
        store.lastChangeType = .reset

        let id = try await phoneCopies("into the middle", at: place - 1, title: "From the phone")
        try await settle()
        let index = store.items.firstIndex { $0.uniqueId == id }
        try await expect(index.map { $0 > 3 } == true, "a clip from the phone is at \(index ?? -1) in the panel")
        try await expect(isSorted(store.items), "the panel is out of order")
        try await expect(isSorted(store.recentItemsCache), "the recent clips are out of order")
        try await expect(store.lastChangeType == .synced, "a clip from the phone would move the selection")
        try await expect(store.items.first { $0.uniqueId == id }?.customTitle == "From the phone", "the name of a new clip is missing")
        try await expect(try await outbox().isEmpty, "a clip from the phone came back as an echo")

        let shown = store.items.first { $0.uniqueId == id }
        try await expect(shown?.appName == "Deck iOS" && shown?.sourceIconFilePath == Bundle.main.bundlePath, "a new phone clip lacks its Deck source")
        // The clock of the phone is a few seconds ahead.
        let later = Date().addingTimeInterval(5)
        try await phone.edit(at: later) {
            try $0.rename(DocumentKey(.clip, id), to: "Renamed")
            try $0.move(DocumentKey(.clip, id), to: "work")
            try $0.use(DocumentKey(.clip, id), at: later)
        }
        try await settle()
        try await expect(shown?.customTitle == "Renamed", "a name did not reach the open panel")
        try await expect(shown?.tagId == DeckUserDefaults.userTags.first?.id, "a tag did not reach the open panel")
        try await expect(store.items.first === shown, "a clip that was used on the phone is not first")

        try await phone.edit { try $0.delete(DocumentKey(.clip, id)) }
        try await settle()
        try await expect(try await row(id) == nil, "a clip that was deleted on the phone is still in the history")
        try await expect(!store.items.contains { $0.uniqueId == id }, "a clip that was deleted on the phone is still in the panel")
        try await expect(!store.recentItemsCache.contains { $0.uniqueId == id }, "a clip that was deleted on the phone is still remembered")
        try await expect(NSPasteboard.general.changeCount == pasteboard, "sync wrote to the clipboard")
        try await expectQuiet("after receiving")
    }

    private func tags() async throws {
        let id = try await phoneCopies("before its tag", age: 3)
        try await phone.edit { try $0.move(DocumentKey(.clip, id), to: "later") }
        try await exchange()
        await runHistory()
        try await expect(try await row(id) == nil, "a clip is shown without its tag")
        try await phone.edit { try $0.write(Tag(id: "later", name: "Later", color: 3, position: 0.5)) }
        try await settle()
        let later = DeckUserDefaults.userTags.first { $0.name == "Later" }
        try await expect(later != nil, "a tag of the phone did not arrive")
        try await expect(DeckViewModel.shared.tags.contains { $0.name == "Later" }, "a tag of the phone is not in the panel")
        try await expect(try await row(id)?.tagId == later?.id, "a clip did not get the tag that came later")
        try await expect(userTagNames() == ["Later", "work"], "the order of tags is \(userTagNames())")

        guard let later else { return }
        DeckViewModel.shared.updateTag(later, name: "Sooner", color: DeckTag.colorPalette[2])
        DeckViewModel.shared.beginTagReordering()
        DeckViewModel.shared.moveTag(tagId: later.id, to: 99)
        DeckViewModel.shared.finishTagReordering()
        try await settle()
        let onPhone = try await phone.document(DocumentKey(.tag, "later")).flatMap { Tag(id: "later", $0) }
        try await expect(onPhone?.name == "Sooner" && onPhone?.color == 2, "a changed tag is \(String(describing: onPhone)) on the phone")
        try await expect(onPhone.map { $0.position > 1 } == true, "a moved tag did not move on the phone")

        DeckViewModel.shared.addTag(name: "Third", color: DeckTag.colorPalette[1])
        try await settle()
        let third = try await phone.documents(.tag).compactMap { Tag(id: $0.0.id, $0.1) }.first { $0.name == "Third" }
        try await expect(third != nil, "a new tag did not reach the phone")
        DeckViewModel.shared.selectedTagId = later.id
        try await phone.edit { try $0.delete(DocumentKey(.tag, "later")) }
        try await settle()
        try await expect(userTagNames() == ["work", "Third"], "the tags are \(userTagNames())")
        try await expect(DeckViewModel.shared.selectedTagId != later.id, "a deleted tag is still selected")
        try await eventually("clips lose a deleted tag") { try await self.row(id)?.tagId == -1 }

        if let tag = DeckUserDefaults.userTags.first(where: { $0.name == "Third" }) { DeckViewModel.shared.removeTag(tag) }
        try await settle()
        try await expect(try await phone.document(DocumentKey(.tag, third?.id ?? ""))?.isAlive == false, "a deleted tag is still on the phone")
        DeckViewModel.shared.selectedTagId = 1
        try await settle()
        try await expectQuiet("after tags")
    }

    private func dataOfClips() async throws {
        // From the Mac: a long text, a formatted one, a picture and a picture file.
        let source = HistoryBlobSource(store: database)
        let long = String(repeating: "长文本 and ", count: 9_000)
        let longID = try await save(long, age: 2)
        let rtf = try NSAttributedString(string: "formatted", attributes: [.font: NSFont.boldSystemFont(ofSize: 12)])
            .data(from: NSRange(location: 0, length: 9), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let archive = try PropertyListSerialization.data(
            fromPropertyList: ["entries": [["type": "public.rtf"], ["type": "public.html", "data": Data("<b>formatted</b>".utf8)]]], format: .binary, options: 0)
        let rich = ClipboardItem(
            pasteboardType: .rtf, data: rtf, previewData: nil, timestamp: now - 2, appPath: "", appName: "", searchText: "formatted",
            contentLength: 9, itemType: .richText, representationData: archive)
        _ = await database.insert(item: rich)
        let image = Self.png(side: 900)
        let imageID = try await save(picture: image, age: 2)
        let picture = URL(fileURLWithPath: database.getStorageDirectory()).appendingPathComponent("A picture.png")
        try image.write(to: picture)
        let fileID = try await save(picture.path, age: 2, type: .fileURL, itemType: .image)
        let severalID = try await save("\(picture.path)\n/private/tmp", age: 2, type: .fileURL, itemType: .image)
        try await settle()

        let longClip = try await phoneClip(longID)
        try await expect(longClip?.content.text == ClipText(long).inline, "a long text is not cut")
        try await expect(longClip?.content.length == (long as NSString).length, "the length of a long text is wrong")
        try await expect(try Self.bytes(await source.blob(for: longID)) == Data(long.utf8), "the data of a long text is wrong")
        try await expect(longClip?.content.blob?.size == long.utf8.count, "the size of a long text is wrong")
        let richBlob = try Self.bytes(await source.blob(for: rich.uniqueId))
        try await expect(richBlob.flatMap(ClipPayload.init) == ClipPayload(data: rtf, archive: archive), "the data of a formatted text is wrong")
        try await expect(try await phoneClip(rich.uniqueId)?.content.blob?.size == richBlob?.count, "the size of a formatted text is wrong")
        for (id, name) in [(imageID, nil), (fileID, "A picture.png")] {
            let clip = try await phoneClip(id)?.content
            try await expect(clip?.kind == .image && clip?.type == "public.png" && clip?.width == 900 && clip?.height == 900, "a picture is \(String(describing: clip))")
            try await expect(clip?.thumbnail.map { $0.count <= 32 * 1024 && NSImage(data: $0) != nil } == true, "the small picture is wrong")
            try await expect(clip?.blob?.name == name && clip?.blob?.size == image.count, "the data of a picture is described wrongly")
            try await expect(try Self.bytes(await source.blob(for: id)) == image, "the data of a picture is wrong")
        }
        try await expect(try await phoneClip(severalID) == nil, "several files left the Mac")
        guard let richBlob else { throw Failure(description: "no formatted text for undo") }
        try await undoPayloads([longID: Data(long.utf8), rich.uniqueId: richBlob, imageID: image, fileID: image])

        // To the Mac: the data comes a moment after the clip.
        let other = Self.png(side: 300)
        let otherID = other.sha256Hex
        try await phone.edit { [now] in
            try $0.write(Clip(
                id: otherID, content: .init(kind: .image, type: "public.png", text: "", length: other.count, blob: .init(size: other.count)),
                used: Date(timeIntervalSince1970: TimeInterval(now - 1))), copied: true)
        }
        try await exchange()
        await runHistory()
        try await Task.sleep(for: .milliseconds(100))
        try await expect(try await row(otherID) == nil, "a picture is shown without its data")
        await cloud.put(other, for: otherID)
        try await eventually("the picture is there once its data is", seconds: 8) { try await self.row(otherID) != nil }
        try await expect(try await database.historyPayload(otherID)?.data == other, "the data of a picture from the phone is wrong")

        // A text with other representations is shown at once and gets them later.
        let payload = ClipPayload(data: Data("with formats".utf8), archive: try PropertyListSerialization.data(
            fromPropertyList: ["entries": [["type": "public.utf8-plain-text"], ["type": "public.html", "data": Data("<i>with formats</i>".utf8)]]],
            format: .binary, options: 0))
        let formatsID = ClipboardRepresentations.uniqueID(primaryData: payload.data, archive: payload.archive)
        try await phone.edit { [now] in
            try $0.write(Clip(
                id: formatsID, content: .init(kind: .text, type: "public.utf8-plain-text", text: "with formats", blob: .init(size: payload.blob.count)),
                used: Date(timeIntervalSince1970: TimeInterval(now - 1))), copied: true)
        }
        try await exchange()
        await runHistory()
        try await expect(try await row(formatsID) != nil, "a text waits for its other representations")
        await cloud.put(payload.blob, for: formatsID)
        try await eventually("a text gets its other representations", seconds: 8) { try await self.database.historyPayload(formatsID) == payload }

        // The same for a long text and a formatted one.
        for (data, type, text, length) in [(Data(long.reversed().description.utf8), "public.utf8-plain-text", "", 0), (rtf, "public.rtf", "formatted", 9)] {
            let whole = type == "public.rtf" ? text : String(decoding: data, as: UTF8.self)
            let id = ClipPayload(data: data).blob.sha256Hex
            await cloud.put(data, for: id)
            try await phone.edit { [now] in
                try $0.write(Clip(
                    id: id, content: .init(
                        kind: type == "public.rtf" ? .richText : .text, type: type, text: ClipText(whole).inline,
                        length: type == "public.rtf" ? length : whole.count, blob: .init(size: data.count)),
                    used: Date(timeIntervalSince1970: TimeInterval(now - 1))), copied: true)
            }
            try await settle()
            try await eventually("a text with data is there") { try await self.row(id) != nil }
            let record = try await database.historyRecords([id]).first
            try await expect(record?.text == whole && record?.type == type, "a text with data is \(record?.text.prefix(40) ?? "missing")")
            try await expect(try await database.historyPayload(id)?.data == data, "the data of a text is wrong")
        }
        try await settle()
        try await expectQuiet("after data")
    }

    private func bothAtOnce() async throws {
        let id = try await save("changed on both", age: 1)
        try await settle()
        guard let rowID = try await row(id)?.id else { throw Failure(description: "a clip is missing") }
        try await phone.edit { try $0.move(DocumentKey(.clip, id), to: "work") }
        await database.updateCustomTitle(id: rowID, customTitle: "Named here")
        try await settle()
        for clip in [try await phoneClip(id), try await macClip(id)] {
            try await expect(clip?.title == "Named here" && clip?.tag == "work", "a name and a tag given at once are \(String(describing: clip))")
        }
        try await expect(try await row(id)?.title == "Named here", "the name is gone on the Mac")
        try await expect(try await row(id)?.tagId == DeckUserDefaults.userTags.first?.id, "the tag did not reach the Mac")

        // A change that the replica does not know yet is not overwritten by one from the phone.
        try await phone.edit { try $0.rename(DocumentKey(.clip, id), to: "Named there") }
        try await exchange()
        await database.updateCustomTitle(id: rowID, customTitle: "Named here again")
        let place = try await database.syncPlace()
        _ = try await database.applySync(
            [.init(uniqueId: id, action: .update(SyncRowUpdate(title: "Named there")), waits: false)], from: place, to: place.sequence)
        try await expect(try await row(id)?.title == "Named here again", "a change from the phone overwrote a newer one")

        // Changes that were read from another place are not written: the history has gone on, or it has moved.
        let item = clip("read from another place", age: 1)
        for start in [DeckSQLManager.SyncPlace(replica: place.replica, sequence: place.sequence - 1), DeckSQLManager.SyncPlace(replica: "another")] {
            let isWritten = (try? await database.applySync([.init(uniqueId: item.uniqueId, action: .insert(item), waits: false)], from: start, to: 1)) != nil
            try await expect(!isWritten, "changes from \(start) were written at \(place)")
        }
        try await expect(try await row(item.uniqueId) == nil, "a clip from another place is in the history")
        try await expect(try await database.syncPlace() == place, "changes from another place moved the place to \(try await database.syncPlace())")
        try await settle()
        try await expect(try await phoneClip(id)?.title == "Named here again", "the newer name did not win")

        // Used here after it was deleted there.
        try await phone.edit { try $0.delete(DocumentKey(.clip, id)) }
        try await save("changed on both", age: -100)
        try await settle()
        try await expect(try await row(id) != nil, "a clip that was copied after a delete is gone")
        try await expect(try await phoneClip(id) != nil, "a clip that was copied after a delete is not on the phone")
        try await expectQuiet("after both at once")
    }

    /// The app may end between writing one database and the other.
    private func replays() async throws {
        let (copied, deleted) = (try await save("recorded twice", age: 1), try await save("deleted twice", age: 1))
        try await settle()
        _ = await store.deleteItemByUniqueId(deleted)
        await database.updateCustomTitle(id: try await row(copied)?.id ?? 0, customTitle: "Twice")
        let rows = try await outbox()
        try await settle()
        let (history, clips) = (try await dump(), try await phoneState())

        // The replica has the changes, but they are still in the outbox.
        try await database.syncWork { db in
            for row in rows { try db.run("INSERT INTO SyncOutbox(unique_id, op) VALUES (?, ?)", row.uniqueId, row.operation.rawValue) }
        }
        try await settle()
        try await expect(try await dump() == history, "the history changed when the outbox was sent twice")
        try await expect(try await phoneState() == clips, "the phone changed when the outbox was sent twice")

        // The history was restored from a backup and reads the replica again. What upkeep removed
        // may come back.
        try await database.syncWork { db in _ = try db.run("UPDATE SyncControl SET sequence = 0") }
        try await settle()
        let known = Set(history.map(\.uniqueId))
        try await expect(try await dump().filter { known.contains($0.uniqueId) } == history, "the history changed when the replica was read twice")
        try await expect(try await phoneState() == clips, "the phone changed when the replica was read twice")
        try await expectQuiet("after a second reading")

        // The history is lost and begins again with nothing.
        let shared = Set(try await mac.documents(.clip).filter(\.1.isAlive).map(\.0.id))
        for id in shared { if let blob = try Self.bytes(await HistoryBlobSource(store: database).blob(for: id)) { await cloud.put(blob, for: id) } }
        try await database.syncWork { db in
            try db.transaction { try DeckSQLManager.keepingToThisMac(db) { _ = try db.run("DELETE FROM ClipboardHistory") } }
            try db.run("UPDATE SyncControl SET sequence = 0")
        }
        try await settle()
        try await eventually("all clips come back") { Set(try await self.historyRecords().map(\.uniqueId)) == shared }
        try await expect(try await phoneState() == clips, "losing the history changed the phone")
    }

    private func goneRecords() async throws {
        // The last change of all belongs to the record that disappears, so its number is given again.
        let id = try await save("whose record disappears", age: 1)
        try await settle()
        try await phone.edit { try $0.use(DocumentKey(.clip, id), at: Date()) }
        try await settle()
        await cloud.remove(DocumentKey(.clip, id))
        try await exchange()
        let next = try await phoneCopies("after a record disappeared", age: 1)
        try await settle()
        try await expect(try await row(id) == nil, "a clip is still there although its record is gone")
        try await expect(try await row(next) != nil, "a clip was missed after a record disappeared")

        // A tag that no device has any more.
        let orphan = try await phoneCopies("with a tag that is gone", age: 1)
        try await phone.edit { try $0.move(DocumentKey(.clip, orphan), to: "long gone") }
        try await settle()
        try await expect(try await row(orphan)?.tagId == -1, "a clip waits for a tag that does not exist")
        try await expectQuiet("after gone records")
    }

    private func protection() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("deck-sync-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let file = ReplicaFile(directory: folder)
        let keys = (0..<500).map { DocumentKey(.clip, "clip \($0)") }
        func open(isProtected: Bool) async throws -> (String, Int) {
            let replica = try await file.open(device: 1, isProtected: isProtected) { _ in }
            let identity = try await ReplicaFile.identity(of: replica)
            var readable = 0
            for key in keys where try await replica.document(key)?[1] == Data("a secret sentence".utf8) { readable += 1 }
            return (identity, readable)
        }
        func isReadable() throws -> Bool {
            try ["", "-wal"].contains { suffix in
                guard FileManager.default.fileExists(atPath: file.path + suffix) else { return false }
                return try Data(contentsOf: URL(fileURLWithPath: file.path + suffix)).range(of: Data("a secret sentence".utf8)) != nil
            }
        }
        do {
            let replica = try await file.open(device: 1, isProtected: false) { _ in }
            _ = try await ReplicaFile.identity(of: replica)
            try await replica.edit { for key in keys { try $0.set(key, 1, to: Data("a secret sentence".utf8)) } }
        }
        let first = try await open(isProtected: false)
        try await expect(try isReadable(), "the check does not see plain text")
        SecurityService.historyKey.forget()
        (IsolatedKeychain["history"], IsolatedKeychain["history.own"]) = (Data(repeating: 7, count: 32), nil)
        let sealed = try await open(isProtected: true)
        try await expect(sealed == first && sealed.1 == keys.count, "the protected file is \(sealed)")
        try await expect(try !isReadable(), "the protected file has plain text")
        let plain = try await open(isProtected: false)
        try await expect(plain == first, "the file is \(plain) after protection ended")
        _ = try await open(isProtected: true)

        let moved = ReplicaFile(directory: folder + "/moved")
        try FileManager.default.createDirectory(atPath: moved.directory, withIntermediateDirectories: true)
        try await file.copy(to: moved, from: file.open(device: 1, isProtected: true) { _ in })
        let copy = try await moved.open(device: 1, isProtected: true) { _ in }
        try await expect(try await ReplicaFile.identity(of: copy) == first.0, "a moved file counts as another one")
        try await expect(try await copy.documents(.clip).count == keys.count, "a moved file has lost something")

        // A file that cannot be converted for a while stays as it is.
        var isOpenedWhileBusy = false
        do {
            let writer = try Database(path: file.path)
            try writer.execute("BEGIN IMMEDIATE")
            isOpenedWhileBusy = (try? await file.open(device: 1, isProtected: false) { _ in }) != nil
            try writer.execute("ROLLBACK")
        }
        try await expect(!isOpenedWhileBusy, "a busy file was opened")
        try await expect(try await open(isProtected: true) == sealed, "a busy file was made anew")

        // Nor while the Keychain cannot be read.
        IsolatedKeychain.setLocked(true)
        SecurityService.historyKey.forget()
        let isOpenedWhileLocked = (try? await file.open(device: 1, isProtected: false) { _ in }) != nil
        IsolatedKeychain.setLocked(false)
        try await expect(!isOpenedWhileLocked, "a file was opened while the Keychain was locked")
        try await expect(try await open(isProtected: true) == sealed, "a file was made anew while the Keychain was locked")

        SecurityService.historyKey.forget()
        (IsolatedKeychain["history"], IsolatedKeychain["history.own"]) = (nil, nil)
        let anew = try await open(isProtected: false)
        try await expect(anew.0 != first.0 && anew.1 == 0, "a file without its key was not made anew")
        // A damaged file is made anew.
        file.remove()
        try Data("not a database".utf8).write(to: URL(fileURLWithPath: file.path))
        let damaged = try await open(isProtected: false)
        try await expect(damaged.0 != anew.0 && damaged.1 == 0, "a damaged file was not made anew")
    }

    /// The service without iCloud, and a phone that joins it with a code over a network in memory.
    private func nearby() async throws {
        await history.stop()
        database.stopSyncRecording()
        try await expect(try await triggers() == 0, "triggers are left")
        try await expect(try await database.syncPlace() == DeckSQLManager.SyncPlace(), "the place is left")
        file.remove()

        let service = CloudSyncService.shared
        service.setNearbyOn(true)
        // A code that is asked for while sync switches on comes once it is on.
        service.showCode()
        await service.settle()
        guard let replica = service.debugReplica else { throw Failure(description: "the service has no replica") }
        try await expect(try await replica.documents(.clip).isEmpty, "the history was read before a device came near")
        // Without iCloud the key cannot change, and the settings say so.
        let isRefused: Bool
        do {
            try await service.setMode(.pairedOnly)
            isRefused = false
        } catch {
            isRefused = true
        }
        try await expect(isRefused, "changing the key without iCloud did nothing and said nothing")

        let other = try Replica(path: ":memory:", device: 3)
        let picture = ClipPayload(data: Self.png(side: 300))
        let pictureID = picture.data.sha256Hex
        let textID = Self.id("only on the phone")
        try await other.edit { [now] editor in
            let used = Date(timeIntervalSince1970: TimeInterval(now))
            try editor.write(DeviceProfile(id: "phone", name: "iPhone", model: .phone, seen: Date()))
            try editor.write(Clip(id: textID, content: .init(kind: .text, type: "public.utf8-plain-text", text: "only on the phone", device: "phone"), used: used), copied: true)
            try editor.write(
                Clip(id: pictureID, content: .init(kind: .image, type: "public.png", text: "", blob: .init(size: picture.blob.count), device: "phone"), used: used), copied: true)
        }
        let desks = OSAllocatedUnfairLock(initialState: 0)
        let phone = NearbyLink(
            replica: other, device: "phone", model: .phone, network: DeviceLinks.debugNetwork, secrets: PhoneSecrets(),
            original: { $0 == pictureID ? .data(picture.blob) : Self.phoneOriginal($0) },
            receive: { if case .relay(let message) = $0, case .desk = message.body { desks.withLock { $0 += 1 } } })
        try await phone.start()

        try await eventually("the service shows a code") { service.pairingCode != nil }
        guard let code = service.pairingCode else { return }
        try await expect(try await service.debugNearby?.isPaired == false, "a code that nobody scanned made the Mac paired")
        _ = try await phone.join(PairingCode(code.text))
        try await eventually("the code is gone after it was used") { service.pairingCode == nil }
        try await expect(try await service.debugNearby?.isPaired == true, "the Mac is not paired after the phone joined")
        try await eventually("the phone is nearby") { service.nearbyDevices == ["phone": .network] }
        try await eventually("the service reads the history", seconds: 20) { try await self.database.syncPlace().isComplete }
        try await eventually("the picture of the phone arrives") { try await self.database.historyPayload(pictureID)?.data == picture.data }
        let expected = try await historyRecords().filter { $0.canLeave && !($0.isFile && $0.text.contains("/private/tmp")) }.count
        try await eventually("the phone has everything") { try await other.documents(.clip).filter(\.1.isAlive).count == expected }
        try await expect(try await historyTexts().contains("only on the phone"), "a clip of the phone did not arrive")
        let sources = try await database.historyRecords([textID, pictureID])
        try await expect(sources.count == 2 && sources.allSatisfy { $0.appName == "Deck iOS" && $0.appPath == SyncSource.devicePath },
                         "the nearby text or picture lacks its Deck iOS source")
        try await eventually("both are in the list of devices") { service.devices.map(\.id) == [service.thisDevice, "phone"] }

        var start = ContinuousClock.now
        let id = try await save("while the service runs", age: 0)
        try await eventually("the phone hears of a new clip") { try await other.document(DocumentKey(.clip, id))?.isAlive == true }
        print("CLOUD_SYNC_COST a new clip to a phone nearby: \(start.duration(to: .now).formatted(.units(allowed: [.milliseconds])))")
        start = .now
        try await other.edit { [now] in
            try $0.write(Clip(id: Self.id("later"), content: .init(kind: .text, type: "public.utf8-plain-text", text: "later"), used: Date(timeIntervalSince1970: TimeInterval(now + 5))), copied: true)
        }
        await phone.push()
        try await eventually("the history hears of a new clip") { try await self.historyTexts().contains("later") }
        print("CLOUD_SYNC_COST a new clip from a phone nearby: \(start.duration(to: .now).formatted(.units(allowed: [.milliseconds])))")
        let large = try await save(picture: Self.png(side: 310), age: 1)
        try await eventually("the phone gets a picture") { try await phone.blob(large) != nil }
        try await nearbyFiles(phone, other)
        try await deviceSources(in: other, via: "nearby") { await phone.push() }

        // The AI needs no iCloud either.
        RemoteAIService.shared.isOn = true
        try await eventually("the phone hears which models there are") { desks.withLock { $0 } > 0 }
        RemoteAIService.shared.isOn = false

        // A device that was removed cannot come back.
        try await expect(await service.isPaired(with: "phone"), "the phone does not count as paired")
        try await service.remove("phone")
        try await eventually("the phone is gone") { service.nearbyDevices.isEmpty && service.devices.map(\.id) == [service.thisDevice] }
        let secret = try await save("after the phone was removed", age: 0)
        try await Task.sleep(for: .milliseconds(500))
        try await expect(service.nearbyDevices.isEmpty, "a removed device is connected")
        try await expect(try await other.document(DocumentKey(.clip, secret)) == nil, "a removed device still gets clips")
        if !CloudSyncService.usesICloud { try await removeWhileNearbyIsOff(phone) }
        await phone.stop()

        // Switched off and on again before switching off is done, it goes on recording.
        service.setNearbyOn(false)
        service.setNearbyOn(true)
        await service.settle()
        try await expect(try await triggers() > 0, "switching off and on at once stopped recording")
        let again = try await save("after switching off and on", age: 0)
        try await eventually("a new clip leaves after switching off and on") {
            try await service.debugReplica?.document(DocumentKey(.clip, again))?.isAlive == true
        }

        service.setNearbyOn(false)
        await service.settle()
        try await expect(try await triggers() == 0, "triggers are left after switching off")
        try await save("after switching off", age: 0)
        try await expect(try await outbox().isEmpty, "something is recorded after switching off")
        try await expect(!FileManager.default.fileExists(atPath: file.path), "the sync file is left after switching off")
        try await expect(service.status == .off && service.devices.isEmpty, "the status is \(service.status)")
        service.showCode()
        try await eventually("a code that cannot be made is no longer shown") { !service.isShowingCode }

        // Clearing the history is something that a person does.
        database.startSyncRecording {}
        let count = try await historyRecords().filter { !HistoryRecord.staysHere(isTemporary: $0.isTemporary, tagId: $0.tagId) }.count
        _ = store.clearHistoryAndReset()
        let recorded = try await outbox().map(\.operation)
        try await expect(recorded == [.clear] + Array(repeating: .cleared, count: count), "clearing the history recorded \(recorded)")
        database.stopSyncRecording()
    }

    private struct PhoneSecrets: SecretStore {
        private let items = OSAllocatedUnfairLock(initialState: [String: Data]())
        func read(_ name: String) throws -> Data? { items.withLock { $0[name] } }
        func write(_ name: String, _ data: Data?) throws { items.withLock { $0[name] = data } }
    }

    // MARK: Cost

    private func measure() async throws {
        let count = 3_000
        func time(_ what: String, _ work: () async throws -> Void) async throws {
            let start = ContinuousClock.now
            try await work()
            let duration = start.duration(to: .now) / Double(count)
            print("CLOUD_SYNC_COST \(what): \(duration.formatted(.units(allowed: [.microseconds]))) per clip")
        }
        func insert(_ name: String) async throws {
            for index in 0..<count { try await save("\(name) \(index) " + String(repeating: "word ", count: 40), age: Int64(index)) }
        }
        try await time("storing without sync") { try await insert("first") }
        database.startSyncRecording {}
        try await time("storing with sync") { try await insert("second") }
        for batch in 0..<(count / 100) {
            try await phone.edit { [now] editor in
                for index in 0..<100 {
                    let text = "phone \(batch) \(index) " + String(repeating: "word ", count: 40)
                    try editor.write(
                        Clip(id: Self.id(text), content: .init(kind: .text, type: "public.utf8-plain-text", text: text),
                             used: Date(timeIntervalSince1970: TimeInterval(now - Int64(batch * 100 + index)))), copied: true)
                }
            }
        }
        try await exchange()
        try await history.join()
        try await time("sending the outbox") { try await history.sendOutbox() }
        try await time("receiving, with the own \(count) and others") { _ = try await history.receiveChanges() }
        try await time("reading the history of \(2 * count) more") { while try await history.readHistory() {} }
        try await time("receiving nothing") { for _ in 0..<count { _ = try await history.receiveChanges() } }
    }

    // MARK: Both sides

    func exchange() async throws {
        for replica in [mac, phone, mac] { try await cloud.exchange(with: replica) }
    }

    func settle() async throws {
        for _ in 0..<3 {
            await runHistory()
            try await exchange()
        }
        await history.caughtUp()
        await runHistory()
    }

    func runHistory() async {
        await history.run()
        while await history.isRunning { try? await Task.sleep(for: .milliseconds(5)) }
    }

    /// Waits until the time of day is past the newest stamp in the documents of both devices, which the
    /// phone put ahead in `receiving`, so that what they do next is stamped with the time of day.
    func waitForTimeOfDay() async throws {
        var newest = Stamp.zero
        for replica in [mac, phone] {
            for kind in DocumentKey.Kind.allCases {
                for (_, document) in try await replica.documents(kind) { newest = max(newest, document.newest) }
            }
        }
        let ahead = Int64(newest.milliseconds) - Int64(Date().timeIntervalSince1970 * 1000)
        if ahead >= 0 { try await Task.sleep(for: .milliseconds(ahead + 1)) }
    }

    /// Nothing is left to do, and looking again does nothing.
    func expectQuiet(_ moment: String) async throws {
        try await settle()
        try await expect(try await outbox().isEmpty, "the outbox is not empty \(moment)")
        try await expect(try await database.syncWaiting().isEmpty, "\(try await database.syncWaiting().count) clips wait \(moment)")
        let (history, clips, sequence) = (try await dump(), try await phoneState(), try await database.syncPlace().sequence)
        try await settle()
        try await expect(try await dump() == history, "the history is not at rest \(moment)")
        try await expect(try await phoneState() == clips, "the phone is not at rest \(moment)")
        try await expect(try await database.syncPlace().sequence == sequence, "the replica is not at rest \(moment)")
        try await expect(isSorted(store.items), "the panel is out of order \(moment)")
    }

    private func openPanel() async throws {
        store.setPanelActive(true)
        await store.loadInitialData()
    }

    @discardableResult
    func phoneCopies(_ text: String, age: Int64 = 0, at time: Int64? = nil, title: String = "") async throws -> String {
        let id = Self.id(text)
        let used = Date(timeIntervalSince1970: TimeInterval(time ?? now - age))
        try await phone.edit {
            try $0.write(
                Clip(id: id, content: .init(kind: .text, type: "public.utf8-plain-text", text: text, device: "phone"), title: title, used: used),
                copied: true)
        }
        return id
    }

    func phoneClip(_ id: String) async throws -> Clip? {
        try await phone.document(DocumentKey(.clip, id)).flatMap { Clip(id: id, $0) }
    }

    private func macClip(_ id: String) async throws -> Clip? {
        try await mac.document(DocumentKey(.clip, id)).flatMap { Clip(id: id, $0) }
    }

    private func content(_ id: String) async throws -> Document.Field? {
        try await phone.document(DocumentKey(.clip, id))?.field(Clip.Field.content)
    }

    /// Everything that the phone shows.
    private func phoneState() async throws -> Set<Clip> {
        Set(try await phone.documents(.clip).compactMap { Clip(id: $0.0.id, $0.1) })
    }

    func phoneClips() async throws -> Set<String> {
        Set(try await phoneState().map(\.content.text))
    }

    // MARK: History

    nonisolated static func id(_ text: String) -> String { Data(text.utf8).sha256Hex }

    private func clip(
        _ text: String, age: Int64, title: String? = nil, type: PasteboardType = .string, itemType: ClipItemType = .text, tagId: Int = -1,
        isTemporary: Bool = false
    ) -> ClipboardItem {
        ClipboardItem(
            pasteboardType: type, data: Data(text.utf8), previewData: nil, timestamp: now - age, appPath: "/System/Applications/Notes.app",
            appName: "Notes", customTitle: title, searchText: text, contentLength: (text as NSString).length, tagId: tagId,
            isTemporary: isTemporary, itemType: itemType)
    }

    @discardableResult
    func save(
        _ text: String, age: Int64, title: String? = nil, type: PasteboardType = .string, itemType: ClipItemType = .text, tagId: Int = -1,
        isTemporary: Bool = false
    ) async throws -> String {
        let item = clip(text, age: age, title: title, type: type, itemType: itemType, tagId: tagId, isTemporary: isTemporary)
        guard await database.insert(item: item) > 0 else { throw Failure(description: "a clip was not stored") }
        return item.uniqueId
    }

    private func save(picture: Data, age: Int64) async throws -> String {
        let item = ClipboardItem(
            pasteboardType: .png, data: picture, previewData: nil, timestamp: now - age, appPath: "", appName: "", searchText: "",
            contentLength: picture.count, itemType: .image)
        guard await database.insert(item: item) > 0 else { throw Failure(description: "a picture was not stored") }
        return item.uniqueId
    }

    /// Noise, which does not compress well.
    static func png(side: Int) -> Data {
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        var value = UInt32(side)
        for index in bytes.indices where index % 4 != 3 {
            value = value &* 1_664_525 &+ 1_013_904_223
            bytes[index] = UInt8(truncatingIfNeeded: value >> 24)
        }
        let image = CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
    }

    func row(_ id: String) async throws -> HistoryRowState? { try await database.historyStates([id])[id] }

    private func historyRecords() async throws -> [HistoryRecord] { try await database.historyRecords(before: nil, limit: 10_000).records }

    func historyTexts() async throws -> [String] { try await historyRecords().map(\.text) }

    /// Everything that a person could notice in the history.
    private func dump() async throws -> [HistoryRecord] { try await historyRecords() }

    func outbox() async throws -> [SyncOutboxRow] { try await database.syncOutbox(limit: 100_000) }

    private func triggers() async throws -> Int64 {
        try await database.syncWork { try $0.scalar("SELECT COUNT(*) FROM sqlite_master WHERE type = 'trigger' AND name LIKE 'SyncOutbox%'") as? Int64 ?? -1 }
    }

    private func userTagNames() -> [String] { DeckViewModel.shared.tags.filter { !$0.isSystem }.map(\.name) }

    private func isSorted(_ items: [ClipboardItem]) -> Bool {
        zip(items, items.dropFirst()).allSatisfy { ($0.timestamp, $0.id ?? 0) > ($1.timestamp, $1.id ?? 0) }
    }

    // MARK: Expectations

    func expect(
        _ condition: @autoclosure @MainActor () async throws -> Bool, _ problem: @autoclosure @MainActor () async throws -> String,
        line: Int = #line
    ) async throws {
        checks += 1
        if try await !condition() { problems.append("line \(line): \(try await problem())") }
    }

    func eventually(_ what: String, seconds: Double = 5, line: Int = #line, _ condition: @MainActor () async throws -> Bool) async throws {
        checks += 1
        let end = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < end {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(description: "line \(line): did not happen: \(what)")
    }
}
#endif
