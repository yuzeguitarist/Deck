// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import CryptoKit
import DeckSync
import Foundation
import os
@preconcurrency import SQLite

/// The app with an encrypted history and a person who refuses, allows or does not answer the question of macOS for its key.
extension MemOptBenchmark {
    /// As the switch in Settings: first the key, then the history.
    static func setEncryption(_ encrypt: Bool, manager: DeckSQLManager, published: (@Sendable () -> Bool)? = nil) async -> Bool {
        guard let key = await SecurityService.requestKey(creating: encrypt) else { return false }
        guard let published else { return await manager.migrateEncryption(encrypt: encrypt, using: key) }
        return await manager.migrateEncryption(encrypt: encrypt, using: key) { _ in published() }
    }

    static func checkKeyAccess(manager: DeckSQLManager) async throws {
        let previousMode = MemOptIsolation.isProtected
        defer {
            MemOptIsolation.isProtected = previousMode
            IsolatedKeychain.setPerson { true }
        }
        func expect(_ condition: Bool, _ problem: String) throws {
            guard condition else { throw BenchError(problem) }
        }
        func clip(_ text: String, _ timestamp: Int64) -> ClipboardItem {
            ClipboardItem(
                pasteboardType: .string, data: Data(text.utf8), previewData: nil, timestamp: timestamp,
                appPath: "", appName: "App", searchText: text, contentLength: text.utf8.count, uniqueId: text, itemType: .text
            )
        }
        func insert(_ text: String, _ timestamp: Int64) async -> Int64 {
            await manager.insert(item: clip(text, timestamp), scheduleSemanticEmbedding: false)
        }
        func texts() async -> [String] {
            await manager.preparePresentationItems(await manager.fetchListPage(limit: 100, cursor: nil))?.map(\.searchText) ?? []
        }
        func stored() async throws -> [String] {
            let rows = await manager.withReadDBAsync { db, table in Array(try db.prepare(table.select(Col.searchText, Col.data))) } ?? []
            return try rows.flatMap { [try $0.get(Col.searchText), String(decoding: try $0.get(Col.data), as: UTF8.self)] }
        }
        // As after a new start, with a key that an older Deck made.
        func startAnew() {
            SecurityService.shared.resetAuthentication()
            (IsolatedKeychain["history.own"], IsolatedKeychain["history.is-ours"]) = (nil, nil)
        }

        let old = ["one", "two", "three"]
        for (index, text) in old.enumerated() { try expect(await insert(text, Int64(index + 1)) > 0, "the first clips were not saved") }
        let attachment = Data(repeating: 0x5C, count: Const.largeBlobThreshold + 1)
        let picture = ClipboardItem(
            pasteboardType: .png, data: attachment, previewData: Data([1]), timestamp: 4, appPath: "", appName: "", searchText: "",
            contentLength: attachment.count, uniqueId: "picture", itemType: .image
        )
        let pictureId = await manager.insert(item: picture, scheduleSemanticEmbedding: false)

        // Without security mode, text with invisible characters but no hidden message does not touch the key.
        try expect(await SecurityService.requestKey(creating: true) != nil, "no key was made")
        startAnew()
        IsolatedKeychain.setPerson { false }
        for text in ["👩‍💻 👨‍👩‍👧", "a\u{200B}b\u{FEFF}c", String(repeating: "\u{200C}", count: 500)] {
            let hidden = await SteganographyService.decodeCopy(itemType: .text, text: text, data: Data(), filePaths: nil)
            try expect(hidden == nil, "found a message in \(text)")
        }
        try expect(IsolatedKeychain.questions == 0, "asked for the key because of invisible characters")

        // A real one asks once, and the copy is recorded meanwhile.
        startAnew()
        IsolatedKeychain.setPerson { true }
        guard let message = await SteganographyService.shared.encode(text: "secret", asZeroWidthWithCover: "cover") else {
            throw BenchError("no hidden message was made")
        }
        try expect(IsolatedKeychain.questions == 1, "making a message asked \(IsolatedKeychain.questions) times")
        let read = await SteganographyService.decodeCopy(itemType: .text, text: message, data: Data(), filePaths: nil)
        try expect(read == "secret", "the hidden message was not read")
        startAnew()
        let slow = DispatchSemaphore(value: 0)
        IsolatedKeychain.setPerson { slow.wait(); return true }
        let clock = ContinuousClock.now
        let unread = await SteganographyService.decodeCopy(itemType: .text, text: message, data: Data(), filePaths: nil)
        try expect(unread == nil && ContinuousClock.now - clock < .seconds(5), "recording waited for the person")
        slow.signal()
        try expect(await SecurityService.loadKey() != nil && IsolatedKeychain.questions == 2, "the answer did not count")

        // Security mode, and a person who first does not answer and then refuses.
        MemOptIsolation.isProtected = true
        try expect(await setEncryption(true, manager: manager), "the history was not encrypted")
        try expect(await texts() == ["", "three", "two", "one"], "the encrypted history cannot be read")
        startAnew()
        IsolatedKeychain.setPerson { slow.wait(); return false }
        var work: [Task<Void, Never>] = []
        for index in 0..<20 {
            work += [
                Task { _ = await insert("unsaved \(index)", 100) },
                Task { _ = await texts() },
                Task { await manager.updateCustomTitle(id: 1, customTitle: "title") },
                Task { _ = await SecurityService.prepareKey() },
                Task { _ = await manager.fetchAll(limit: 10, loadFullData: true) as [ClipboardItem] }
            ]
        }
        var longest = Duration.zero
        let start = ContinuousClock.now
        var last = start
        // What the main thread does without suspending goes on without the key.
        func readAtOnce() { _ = (manager.fetchData(for: 1), manager.fetchSearchText(for: 1)) }
        while last - start < .milliseconds(600) {
            readAtOnce()
            try await Task.sleep(for: .milliseconds(2))
            let now = ContinuousClock.now
            longest = max(longest, now - last)
            last = now
        }
        print("KEY_ACCESS longest stop of the main thread while macOS asks: \(longest)")
        try expect(longest < .milliseconds(200), "the main thread stopped for \(longest)")
        try expect(IsolatedKeychain.questions == 3, "\(IsolatedKeychain.questions - 2) questions at the same time")
        slow.signal()
        for task in work { await task.value }
        for _ in 0..<20 {
            _ = await texts()
            _ = await insert("unsaved", 101)
            _ = await SecurityService.prepareKey()
        }
        try expect(IsolatedKeychain.questions == 3, "asked again after a refusal")
        try expect(SecurityService.shared.needsAccess, "the panel does not tell of the missing access")
        try expect(await texts() == [], "something is shown without the key")
        let sealed = try await stored()
        try expect(sealed.count == 8 && !sealed.contains { $0.contains("unsaved") || old.contains($0) }, "the history has plain text")

        // They allow it in the panel.
        IsolatedKeychain.setPerson { true }
        try expect(await SecurityService.requestKey() != nil && IsolatedKeychain.questions == 4, "the person was not asked")
        try expect(!SecurityService.shared.needsAccess, "the panel still tells of missing access")
        try expect(await texts() == ["", "three", "two", "one"], "the history did not come back")
        try expect(manager.fetchData(for: pictureId) != nil, "the picture did not come back")

        // The screen locks. The item of this team is enough from here on.
        IsolatedKeychain.setPerson { false }
        for _ in 0..<5 {
            SecurityService.shared.resetAuthentication()
            try expect(SecurityService.historyKey.key == nil, "the key stayed while the screen is locked")
            let clips: [ClipboardItem] = await manager.fetchAll(limit: 100, loadFullData: true)
            try expect(clips.filter { $0.data == Data($0.searchText.utf8) }.count == 3, "database work did not wait for the key")
            SecurityService.shared.resetAuthentication()
            try expect(await texts().count == 4, "the history cannot be read after the screen was locked")
        }
        try expect(IsolatedKeychain.questions == 4, "asked for what was allowed")

        // What is copied while macOS asks is saved after the answer, all of it.
        startAnew()
        IsolatedKeychain.setPerson { slow.wait(); return true }
        let copies = (0..<20).map { index in Task { await insert("copy \(index)", Int64(200 + index)) } }
        try await Task.sleep(for: .milliseconds(200))
        slow.signal()
        for copy in copies { try expect(await copy.value > 0, "a copy from while macOS asked was lost") }
        try expect(Set(await texts()).isSuperset(of: (0..<20).map { "copy \($0)" }), "a copy from while macOS asked cannot be read")
        try expect(IsolatedKeychain.questions == 5, "asked \(IsolatedKeychain.questions - 4) times")

        // The person removes the original by hand. The copy still opens the history, and the original comes back.
        IsolatedKeychain["history"] = nil
        SecurityService.shared.resetAuthentication()
        try expect(await texts().count == 24, "the history was lost with the original of its key")
        try expect(IsolatedKeychain["history"] != nil, "the original did not come back")

        // Encryption is turned off and on. macOS keeps the key of the older Deck, so it goes on without another question.
        startAnew()
        IsolatedKeychain.setPerson { true }
        try expect(await SecurityService.requestKey() != nil && IsolatedKeychain.questions == 6, "the person was not asked for the restored key")
        try expect(await setEncryption(false, manager: manager), "the history was not decrypted")
        MemOptIsolation.isProtected = false
        try expect(await !SecurityService.shared.deleteEncryptionKey(), "macOS let Deck delete the key of another team")
        try expect(await setEncryption(true, manager: manager), "the history was not encrypted with the key that stayed")
        MemOptIsolation.isProtected = true
        try expect(await texts().count == 24, "the history cannot be read with the key that stayed")
        try expect(IsolatedKeychain.questions == 6, "asked again for the key that stayed")
        try expect(await setEncryption(false, manager: manager), "the history was not decrypted")
        MemOptIsolation.isProtected = false

        // Without its key in the Keychain, a plain history is not given up.
        let key = await SecurityService.requestKey(creating: true)
        (IsolatedKeychain["history"], IsolatedKeychain["history.own"]) = (nil, nil)
        try expect(key != nil && SecurityService.historyKey.key == key, "the key is not in the memory")
        let isPublished = OSAllocatedUnfairLock(initialState: false)
        let isEncrypted = await setEncryption(true, manager: manager) {
            isPublished.withLock { $0 = true }
            return true
        }
        try expect(!isEncrypted && !isPublished.withLock { $0 }, "the history was encrypted with a key that is stored nowhere")
        try expect(try await stored().contains("one"), "the history did not go back to plain")

        IsolatedKeychain["history.is-ours"] = nil
        try expect(await SecurityService.requestKey(creating: true) != nil, "no key was made")
        try expect(await SecurityService.shared.deleteEncryptionKey() && IsolatedKeychain["history"] == nil, "the key of this team was not deleted")
        try expect(SecurityService.historyKey.key == nil, "the key is still there")
        try expect(await texts().count == 24, "the plain history cannot be read")

        // A passphrase of an older Deck is replaced and cleared, though macOS keeps it.
        IsolatedKeychain["steganography"] = Data(repeating: 9, count: 32)
        let passphrase = SteganographyKeyStore.shared
        try expect(await SecurityService.passphraseKey.hasKey(), "the older passphrase was not found")
        try expect(await passphrase.storePassphrase("new"), "the passphrase was not saved")
        guard let shared = await SteganographyService.shared.encode(text: "secret", asZeroWidthWithCover: "cover") else {
            throw BenchError("no message was made with the passphrase")
        }
        let opened = await SteganographyService.decodeCopy(itemType: .text, text: shared, data: Data(), filePaths: nil)
        try expect(opened == "secret", "the message with the passphrase was not read")
        try expect(await passphrase.clearSharedKey(), "the passphrase was not cleared")
        try expect(await !SecurityService.passphraseKey.hasKey(), "the cleared passphrase is still there")
        let closed = await SteganographyService.decodeCopy(itemType: .text, text: shared, data: Data(), filePaths: nil)
        try expect(closed == nil, "the cleared passphrase still opens messages")
        try expect(IsolatedKeychain.questions == 6, "asked for a passphrase that was replaced")
    }

    /// What Deck does before the person has answered, and what follows by itself afterwards: at a new start, with a damaged history,
    /// while the screen locks at any moment, and with a history that is partly encrypted.
    static func checkWorkBeforeAccess(manager: DeckSQLManager) async throws {
        let (previousMode, previousBackup) = (MemOptIsolation.isProtected, MemOptIsolation.isRecoveryBackupEnabled)
        defer {
            (MemOptIsolation.isProtected, MemOptIsolation.isRecoveryBackupEnabled) = (previousMode, previousBackup)
            IsolatedKeychain.setPerson { true }
        }
        let store = DeckDataStore.shared
        var problems: [String] = []
        func expect(_ condition: Bool, _ problem: String) { if !condition { problems.append(problem) } }
        func clip(_ text: String, _ timestamp: Int64) -> ClipboardItem {
            ClipboardItem(
                pasteboardType: .string, data: Data(text.utf8), previewData: nil, timestamp: timestamp, appPath: "", appName: "App",
                searchText: text, contentLength: text.utf8.count, uniqueId: text, itemType: .text
            )
        }
        func texts() async -> Set<String> {
            Set(await manager.preparePresentationItems(await manager.fetchListPage(limit: 1000, cursor: nil))?.map(\.searchText) ?? [])
        }
        func eventually(_ problem: String, _ condition: () async -> Bool) async {
            for _ in 0..<200 {
                if await condition() { return }
                try? await Task.sleep(for: .milliseconds(20))
            }
            problems.append(problem)
        }
        /// As a new start with the key that an older Deck made, and a person who has not answered yet.
        func startAnew(answers: Bool) -> DispatchSemaphore {
            SecurityService.shared.resetAuthentication()
            (IsolatedKeychain["history.own"], IsolatedKeychain["history.is-ours"]) = (nil, nil)
            let answer = DispatchSemaphore(value: 0)
            IsolatedKeychain.setPerson {
                answer.wait()
                return answers
            }
            return answer
        }

        let picture = ClipboardItem(
            pasteboardType: .png, data: Data(repeating: 0x5C, count: Const.largeBlobThreshold + 1), previewData: Data([1]), timestamp: 1,
            appPath: "", appName: "", searchText: "", contentLength: Const.largeBlobThreshold + 1, uniqueId: "picture", itemType: .image
        )
        let pictureId = await manager.insert(item: picture, scheduleSemanticEmbedding: false)
        let textId = await manager.insert(item: clip("one", 2), scheduleSemanticEmbedding: false)
        expect(await setEncryption(true, manager: manager), "the history was not encrypted")
        MemOptIsolation.isProtected = true
        let templates = TemplateLibraryService.shared
        let library = templates.createLibrary(name: "Replies")
        expect(templates.addTextItem("reply", to: library), "the template was not saved")

        // Copies go to the history that is open since the start, and are there after the answer. So is everything else.
        var answer = startAnew(answers: true)
        var copied: [Int64] = []
        for index in 0..<10 { store.insertItem(clip("copy \(index)", Int64(10 + index)), completion: { copied.append($0.id ?? -1) }) }
        templates.loadAll()
        expect(templates.getItems(for: library).isEmpty, "a template was read without the key")
        try await Task.sleep(for: .milliseconds(100))
        expect(manager.fetchData(for: textId) == nil && manager.fetchSearchText(for: textId) == nil, "gave out what is stored as if it were content")
        answer.signal()
        await eventually("copies from before the answer were lost: \(copied)") { copied.count == 10 && copied.allSatisfy { $0 > 0 } }
        await eventually("the templates did not come back") { templates.getItems(for: library).count == 1 }

        // What was waiting for the key when security mode went off is not saved sealed: its key goes.
        answer = startAnew(answers: true)
        let late = Task { await manager.insert(item: clip("late", 30), scheduleSemanticEmbedding: false) }
        try await Task.sleep(for: .milliseconds(100))
        MemOptIsolation.isProtected = false
        answer.signal()
        expect(await late.value == -1, "a clip was sealed after security mode went off")
        MemOptIsolation.isProtected = true

        // Turning encryption off waits for the person before anything else stops.
        answer = startAnew(answers: true)
        let turningOff = Task { await setEncryption(false, manager: manager) }
        try await Task.sleep(for: .milliseconds(100))
        expect(!manager.encryptionMigrationInProgress, "copies are dropped while macOS asks")
        MemOptIsolation.isProtected = false
        answer.signal()
        expect(await turningOff.value, "the history was not decrypted")
        let sealed = await manager.withReadDBAsync { db, table in try db.scalar(table.filter(Col.isEncrypted).count) }
        expect(sealed == 0, "\(sealed ?? -1) clips are sealed with a key that goes")
        expect(await setEncryption(true, manager: manager), "the history was not encrypted again")

        // Without security mode, what is still encrypted can be read.
        SecurityService.shared.resetAuthentication()
        let clips: [ClipboardItem] = await manager.fetchAll(limit: 100, loadFullData: true)
        expect(clips.contains { $0.searchText == "one" && $0.data == Data("one".utf8) }, "encrypted clips are missing without security mode")
        MemOptIsolation.isProtected = true

        // The screen locks all the time. Nothing that saves, reads or converts is left half done.
        let locking = Task.detached { while !Task.isCancelled { SecurityService.historyKey.forget(); await Task.yield() } }
        for index in 0..<20 {
            let id = await manager.insert(item: clip("locked \(index)", Int64(40 + index)), scheduleSemanticEmbedding: false)
            expect(id > 0, "a copy was lost when the screen locked")
            await manager.updateCustomTitle(id: id, customTitle: "title \(index)")
            expect(await texts().contains("locked \(index)"), "a clip could not be read when the screen locked")
            let found = await manager.searchWithRegex(pattern: "^title \(index)$", limit: 5)
            expect(found.count == 1, "a title was not found when the screen locked")
            let full: [ClipboardItem] = await manager.fetchAll(limit: 1, loadFullData: true)
            expect(full.first?.data == Data("locked \(index)".utf8), "the data of a clip was not opened when the screen locked")
            let payload = try? await manager.historyPayload("picture")
            expect(payload?.data == picture.data, "a picture for another device was not opened when the screen locked")
            let export = try? await manager.fetchExportRowsBeforeCursor(limit: 100)
            expect(export?.rows.contains { $0.uniqueId == "picture" && $0.data == picture.data } == true, "the export failed when the screen locked")
        }
        locking.cancel()
        await locking.value

        // Both keys go with the screen.
        expect(await SteganographyKeyStore.shared.storePassphrase("words"), "the passphrase was not saved")
        _ = await SecurityService.passphraseKey.load()
        expect(SecurityService.passphraseKey.key != nil, "the passphrase was not read")
        SecurityService.shared.resetAuthentication()
        expect(SecurityService.passphraseKey.key == nil, "the passphrase stayed while the screen is locked")
        expect(await SteganographyKeyStore.shared.clearSharedKey(), "the passphrase was not cleared")

        // A refusal does not count as done.
        answer = startAnew(answers: false)
        answer.signal()
        expect(await SecurityService.prepareKey() == nil, "a refusal gave a key")
        expect(await manager.fetchImages(below: .max, limit: 20) == nil, "pictures that cannot be read count as recognized")
        expect(manager.fetchData(for: pictureId) == nil, "gave out a sealed picture")
        templates.loadAll()
        try await Task.sleep(for: .milliseconds(100))
        expect(templates.getItems(for: library).isEmpty, "a template was read after a refusal")

        // The history is gone, and its backup is encrypted. It comes back once the person allows it, after a refusal as well.
        IsolatedKeychain.setPerson { true }
        expect(await SecurityService.requestKey() != nil, "the person was not asked again")
        await eventually("the templates did not come back after a refusal") { templates.getItems(for: library).count == 1 }
        let before = await texts()
        MemOptIsolation.isRecoveryBackupEnabled = true
        manager.createDatabaseRecoveryBackupNow(synchronous: true)
        let path = manager.databasePaths(for: manager.getStorageDirectory()).dbPath
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        answer = startAnew(answers: false)
        expect(!manager.reinitialize(), "an encrypted backup was restored without its key")
        answer.signal()
        await eventually("nobody was asked for the key of the backup") { SecurityService.historyKey.isRefused }
        IsolatedKeychain.setPerson { true }
        expect(await SecurityService.requestKey() != nil, "the person was not asked for the backup")
        await eventually("the history did not come back") { await texts() == before && !before.isEmpty }

        _ = templates.deleteLibrary(library)
        guard problems.isEmpty else { throw BenchError(problems.joined(separator: "; ")) }
    }
}
#endif
