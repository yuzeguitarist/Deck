// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import DeckSync
import Foundation

extension CloudSyncCheck {
    /// Files of the phone land among the received files and paste as files, and a picture over 256 MB comes as a
    /// picture file. Such a file leaves this Mac as a file again, and goes with its clip: when the clip is deleted
    /// here or on the phone, and when it is too old.
    func files() async throws {
        let received = ReceivedFiles(storage: database.getStorageDirectory())
        let source = HistoryBlobSource(store: database)
        let sent: [(id: String, name: String, type: ClipItemType)] = [
            (try await phoneSends(Self.filled("a document", to: 5_000_000), name: "Notes.pdf", type: "com.adobe.pdf"), "Notes.pdf", .file),
            (try await phoneSends(Self.filled("a video", to: 120_000_000), name: "Trip.mov", type: "com.apple.quicktime-movie"), "Trip.mov", .file),
            (try await phoneSends(Self.picture(side: 67, size: 300_000_000), name: "Panorama.png", type: "public.png", age: 40 * 86_400), "Panorama.png", .image),
        ]
        try await settle()
        for (id, name, type) in sent {
            try await eventually("\(name) of the phone is saved and shown", seconds: 30) {
                guard let row = try await self.row(id) else { return false }
                return self.store.items.contains { $0.id == row.id && $0.uniqueId == id }
            }
            let file = received.folder(of: id).appendingPathComponent(name)
            let item = store.items.first { $0.uniqueId == id }
            try await expect(
                item?.itemType == type && item?.pasteboardType == .fileURL && item?.filesForPaste().map(\.path) == [file.path],
                "\(name) does not paste as a file: \(String(describing: item?.filesForPaste()))")
            try await expect(try Data(contentsOf: file, options: .alwaysMapped).sha256Hex == id, "\(name) is not what the phone sent")
            try await expect(try await database.historyRecords([id]).first?.isReceived == true, "\(name) does not count as received")
            let original = try await source.blob(for: id)
            let given = if case .file(let url) = original { url.resolvingSymlinksInPath().path } else { "" }
            try await expect(given == file.resolvingSymlinksInPath().path, "\(name) does not leave this Mac as its file")
        }
        try await expect(try await row(sent[2].id).map { $0.isFile && $0.isImage } == true, "a picture over 256 MB is not a picture file")
        try await expect(try await phoneClip(sent[0].id)?.content.device == "phone", "a file of the phone was sent back")

        let (document, video, panorama) = (sent[0].id, sent[1].id, sent[2].id)
        await database.updateCustomTitle(id: try await row(document)?.id ?? 0, customTitle: "Read later")
        try await settle()
        try await expect(try await phoneClip(document)?.title == "Read later", "the name of a file from the phone did not reach the phone")

        let isDeleted = await store.deleteItemByUniqueId(document)
        try await expect(isDeleted, "a file from the phone was not deleted")
        try await expect(!FileManager.default.fileExists(atPath: received.folder(of: document).path), "deleting a file left its folder")
        try await phone.edit { try $0.delete(DocumentKey(.clip, video)) }
        try await settle()
        try await expect(try await phone.document(DocumentKey(.clip, document))?.isAlive == false, "deleting a file here did not reach the phone")
        try await expect(try await row(video) == nil, "a file that the phone deleted is still here")
        try await expect(!FileManager.default.fileExists(atPath: received.folder(of: video).path), "a delete on the phone left the folder")

        DeckUserDefaults.historyRetentionDays = 30
        store.clearExpiredData()
        // The reader can see the deletion before the writer removes the folder.
        try await eventually("the folder of an expired file is gone") {
            !FileManager.default.fileExists(atPath: received.folder(of: panorama).path)
        }
        try await expect(try await row(panorama) == nil, "an expired file is still in the history")
        try await expect(try await phoneClip(panorama) != nil, "upkeep deleted a file on the phone")
        DeckUserDefaults.historyRetentionDays = 0
        try await phone.edit { try $0.delete(DocumentKey(.clip, panorama)) }
        for clip in sent { await cloud.drop(clip.id) }
        try await expectQuiet("after files")
    }

    /// A file of the phone nearby arrives among the received files, and a picture file of 100 MB of this Mac reaches
    /// the phone, both a slice at a time.
    func nearbyFiles(_ phone: NearbyLink, _ other: Replica) async throws {
        let data = Self.filled("a file nearby", to: 3_000_000)
        try data.write(to: Self.nearbyFile)
        let id = data.sha256Hex
        try await other.edit { [now] in
            try $0.write(Clip(
                id: id, content: .init(
                    kind: .file, type: "public.zip-archive", text: "Nearby.zip", length: data.count, blob: .init(size: data.count, name: "Nearby.zip"),
                    device: "phone"),
                used: Date(timeIntervalSince1970: TimeInterval(now))), copied: true)
        }
        await phone.push()
        try await eventually("a file of the phone nearby arrives", seconds: 20) { try await self.database.historyRecords([id]).first?.isReceived == true }
        let file = ReceivedFiles(storage: database.getStorageDirectory()).folder(of: id).appendingPathComponent("Nearby.zip")
        try await expect((try? Data(contentsOf: file)) == data, "a file of the phone nearby is not what it sent")
        try? FileManager.default.removeItem(at: Self.nearbyFile)

        let picture = URL(fileURLWithPath: database.getStorageDirectory()).appendingPathComponent("A large picture.png")
        let bytes = Self.picture(side: 68, size: 100_000_000)
        try bytes.write(to: picture)
        let pictureID = try await save(picture.path, age: 0, type: .fileURL, itemType: .image)
        try await eventually("the phone hears of a large picture") { try await other.document(DocumentKey(.clip, pictureID))?.isAlive == true }
        let blob = try await other.document(DocumentKey(.clip, pictureID)).flatMap { Clip(id: pictureID, $0) }?.content.blob
        try await expect(blob?.size == bytes.count && blob?.name == "A large picture.png", "a large picture is described as \(String(describing: blob))")
        let arrived = try await phone.blob(pictureID)
        try await expect(try arrived.map { try Data(contentsOf: $0, options: .alwaysMapped) } == bytes, "a large picture did not reach the phone")
        if let arrived { try? FileManager.default.removeItem(at: arrived) }
    }

    /// What the phone in `nearby` gives.
    nonisolated static func phoneOriginal(_ id: String) -> Original? {
        guard let data = try? Data(contentsOf: nearbyFile, options: .alwaysMapped), data.sha256Hex == id else { return nil }
        return .file(nearbyFile)
    }

    private nonisolated static var nearbyFile: URL { FileManager.default.temporaryDirectory.appendingPathComponent("deck-cloud-sync-nearby.zip") }

    /// The phone copies a file or a picture, whose data the stand-in iCloud has.
    private func phoneSends(_ data: Data, name: String, type: String, age: Int64 = 1) async throws -> String {
        let id = data.sha256Hex
        let isFile = type != "public.png"
        await cloud.put(data, for: id)
        try await phone.edit { [now] in
            try $0.write(Clip(
                id: id, content: .init(
                    kind: isFile ? .file : .image, type: type, text: isFile ? name : "", length: data.count,
                    blob: .init(size: data.count, name: name), device: "phone"),
                used: Date(timeIntervalSince1970: TimeInterval(now - age))), copied: true)
        }
        return id
    }

    /// A picture of this size: readers of pictures skip the zeros after its end.
    private static func picture(side: Int, size: Int) -> Data {
        var data = png(side: side)
        data.append(Data(count: size - data.count))
        return data
    }

    /// A text at the start, then zeros.
    private nonisolated static func filled(_ text: String, to size: Int) -> Data {
        var data = Data(text.utf8)
        data.append(Data(count: size - data.count))
        return data
    }

    /// All bytes of data that is given as data or as a file.
    nonisolated static func bytes(_ original: Original?) throws -> Data? {
        switch original {
        case .data(let data): data
        case .file(let url): try Data(contentsOf: url)
        case nil: nil
        }
    }
}
#endif
