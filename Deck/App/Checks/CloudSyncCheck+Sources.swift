// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import DeckSync
import SQLite

extension CloudSyncCheck {
    func lateDeviceSource(old: String, shared: String, text: String) async throws {
        try await expect(store.items.first { $0.uniqueId == old }?.appName == "", "a clip was attributed to iOS before its device was known")
        store.prepareInitialData()
        await store.preparedTask?.value
        try await expect(store.preparedSnapshot?.items.first { $0.uniqueId == old }?.appName == "", "the old snapshot was not prepared")
        guard let live = store.items.first(where: { $0.uniqueId == old }), let rowID = live.id else { throw Failure(description: "missing old clip") }
        let tag = live.tagId
        live.customTitle = "Editing"
        live.updateTag(42)
        live.updateTimestamp(to: live.timestamp + 1)
        try await phone.edit { try $0.write(DeviceProfile(id: "phone", name: "iPhone", model: .phone, seen: Date())) }
        try await settle()
        let received = store.items.first { $0.uniqueId == old }
        try await expect(received?.customTitle == "Editing" && received?.tagId == 42 && received?.timestamp == live.timestamp,
                         "repair discarded live edits")
        await store.preparedTask?.value
        try await expect(store.preparedSnapshot?.items.first { $0.uniqueId == old }?.appName == "Deck iOS", "a prepared snapshot kept the old source")
        store.setPanelActive(true)
        let committed = store.items.first { $0.uniqueId == old }
        try await expect(committed?.customTitle == "Editing" && committed?.tagId == 42, "committing source repair discarded live edits")
        for item in [received, committed] {
            item?.customTitle = nil
            item?.updateTag(tag)
            item?.updateTimestamp(to: now - 45)
        }
        store.prepareInitialData()
        let generation = store.preparedGeneration
        await store.refreshSyncedSources([rowID])
        try await expect(store.preparedGeneration != generation, "a pending snapshot survived source repair")
        store.cancelPreparedSnapshot()
        try await expect(received?.appName == "Deck iOS", "a phone clip without a source app shows an unknown source")
        try await expect(received?.sourceIconFilePath == Bundle.main.bundlePath, "a phone clip lacks the Deck icon")
        if let received, let path = received.sourceIconFilePath {
            try await expect(await IconCache.shared.loadCGImage(forFile: path) != nil, "the Deck icon did not load")
            let card = HorizontalHistoryCardView(frame: NSRect(x: 0, y: 0, width: 262, height: 262))
            card.appearance = NSAppearance(named: .darkAqua)
            card.configure(item: received, cardSize: 214, trailingSpacing: 0, isSelected: false, quickPasteNumber: nil,
                           queuePosition: nil, selectionNumber: nil, isBlurred: false, isFading: false, isWidthCollapsing: false,
                           isPreviewActive: false, dwellGeneration: 1, backingScale: 2, onTap: { _ in }, onTogglePreview: { _ in }, onDelete: { _ in })
            card.layoutSubtreeIfNeeded()
            try await expect(!card.appIconLayer.isHidden && card.appIconLayer.contents != nil, "the card hid the Deck icon")
            card.retireToPool()
        }
        try await expect(store.items.first { $0.uniqueId == shared }?.appName == "Notes", "the phone replaced a known source")
        try await expect(store.items.first { $0.uniqueId == text }?.appName == "", "a local clip was attributed to Deck")
        try await expect(try await database.historyRecords([old]).first?.appName == "Deck iOS", "the restored source was not saved")
        try await expect(try await phoneClip(old)?.content.app == nil, "the fallback was sent back to the phone")
        // An older version can write another empty source without changing the known devices.
        try await database.syncWork { db in
            try db.transaction(.immediate) {
                try DeckSQLManager.keepingToThisMac(db) {
                    _ = try db.run("UPDATE ClipboardHistory SET app_path = '', app_name = '' WHERE unique_id = ?", old)
                }
            }
        }
        try await history.restoreSources(at: database.syncPlace())
        try await expect(try await database.historyRecords([old]).first?.appName == "Deck iOS", "unchanged devices hid an unlabelled row")
        try await phoneCopies("from the Mac", age: 30)
        try await settle()
        try await expect(store.items.first { $0.uniqueId == text }?.appName == "Deck iOS", "a repeated copy kept an unknown source")
    }

    func cloudSources() async throws {
        let secondMac = try Replica(path: ":memory:", device: 4)
        try await deviceSources(in: secondMac, via: "cloud") {
            try await cloud.exchange(with: secondMac)
            try await settle()
        }
    }

    func deviceSources(in replica: Replica, via channel: String, send: () async throws -> Void) async throws {
        let examples = ["other Mac", "tablet", "Safari"].map { channel + " " + $0 }
        let ids = examples.map(Self.id)
        if channel == "cloud" {
            try await phoneCopies(examples[0], age: 15)
            try await phoneCopies(examples[2], age: 15)
            try await settle()
            try await cloud.exchange(with: replica)
            let moved = ids[2]
            try await database.syncWork { db in
                try db.transaction(.immediate) {
                    try DeckSQLManager.keepingToThisMac(db) {
                        _ = try db.run("UPDATE ClipboardHistory SET app_path = '/Previous/Deck.app' WHERE unique_id = ?", moved)
                    }
                }
            }
            let previous = SyncSource(name: "Deck iOS", path: "/Previous/Deck.app")
            try await expect(SyncSource(name: "Deck macOS", path: "/Previous/Deck Beta.app").isDeviceLabel, "renamed Deck lost its device label")
            try await expect(previous.isDeviceLabel && previous.canReplace && previous.displayPath == Bundle.main.bundlePath,
                             "moving Deck turned a device label into a real app")
            try await expect(!SyncSource(name: "Deck iOS", path: "/Applications/Other.app").canReplace, "an app name alone matched a device")
        }
        try await replica.edit { [now] editor in
            try editor.write(DeviceProfile(id: "other", name: "Desktop", model: .mac, seen: Date()))
            try editor.write(DeviceProfile(id: "tablet", name: "Tablet", model: .tablet, seen: Date()))
            for (index, text) in examples.enumerated() {
                let app: Clip.App? = index == 2 ? .init(name: "Safari", bundleID: "com.apple.Safari") : nil
                let content = Clip.Content(kind: .text, type: "public.utf8-plain-text", text: text,
                                           app: app, device: index == 1 ? "tablet" : "other")
                try editor.write(Clip(id: ids[index], content: content, used: Date(timeIntervalSince1970: TimeInterval(now - 5))), copied: true)
            }
        }
        try await send()
        try await eventually("the source apps arrived via \(channel)") {
            try await self.database.historyRecords(ids).count == ids.count
        }
        let records = try await database.historyRecords(ids)
        for (index, expected) in ["Deck macOS", "Deck iPadOS", "Safari"].enumerated() {
            let record = records.first { $0.uniqueId == ids[index] }
            try await expect(record?.appName == expected, "wrong source for \(examples[index])")
            let path = index == 2 ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari")?.path : SyncSource.devicePath
            try await expect(record?.appPath == path, "wrong icon for \(examples[index])")
        }
        try await replica.edit { editor in
            for id in ids { try editor.delete(DocumentKey(.clip, id)) }
            for id in ["other", "tablet"] { try editor.delete(DocumentKey(.device, id)) }
        }
        try await send()
    }
}
#endif
