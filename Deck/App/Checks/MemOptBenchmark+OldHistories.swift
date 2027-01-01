// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import CryptoKit
import DeckSync
import Foundation
@preconcurrency import SQLite

/// Histories as every published version left them, opened by this one. Whoever updates keeps every clip, also after security mode
/// is turned off and its key is gone.
extension MemOptBenchmark {
    /// The key of the history at the first launch: this team reads it, or macOS asks the person, who allows it at once, first
    /// refuses, or takes a while. Or the Keychain cannot be read at first.
    private nonisolated enum KeyAccess: CaseIterable { case own, allowed, refused, late, locked }

    private struct OldClip {
        let id: String, type: String, kind: String, data: Data, text: String
        var preview: Data?
        var file: String?
        /// Up to 1.1.4, what could not be encrypted was saved as it was.
        var isLeftPlain = false
    }

    /// The versions of the database: 1 in 1.0, 2 in 1.1.0, 3 in 1.1.5, 4 in 1.1.7, 5 in 1.2.0, 6 in 1.2.3, 7 in 1.3.8, 9 in 1.4.4 and
    /// 10 since 1.4.7. No version left 0 behind, and 8 was never published.
    private static let oldVersions = [1, 2, 3, 4, 5, 6, 7, 9, 10]

    static func checkOldHistories(manager: DeckSQLManager) async throws {
        let (previousMode, previousBackup) = (MemOptIsolation.isProtected, MemOptIsolation.isRecoveryBackupEnabled)
        defer {
            (MemOptIsolation.isProtected, MemOptIsolation.isRecoveryBackupEnabled) = (previousMode, previousBackup)
            IsolatedKeychain.setPerson { true }
            IsolatedKeychain.setLocked(false)
        }
        var problems: [String] = []
        var count = 0
        for version in oldVersions {
            for isProtected in [false, true] {
                for access in isProtected ? KeyAccess.allCases : [.own] {
                    count += 1
                    let found = try await problemsOfUpdate(manager: manager, version: version, isProtected: isProtected, access: access)
                    problems += found.map { "version \(version), \(isProtected ? "encrypted, key \(access)" : "plain"): \($0)" }
                }
            }
        }
        problems += try await problemsOfWrongMarks(manager: manager)
        for version in oldVersions {
            for hasFile in [true, false] {
                let found = try await problemsOfBackup(manager: manager, version: version, hasFile: hasFile)
                problems += found.map { "backup of version \(version): \($0)" }
            }
        }
        print("OLD_HISTORIES \(count) updates, \(problems.count) problems")
        for problem in problems { print("OLD_HISTORIES \(problem)") }
        guard problems.isEmpty else { throw BenchError("\(problems.count) problems, the first: \(problems[0])") }
    }

    private static let oldKey = SymmetricKey(data: Data(repeating: 0x42, count: 32))
    private static let picture = Data((0..<9000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    private static let largePicture = Data((0..<Const.largeBlobThreshold + 5000).map { UInt8(truncatingIfNeeded: $0 &* 31) })

    private static func sealed(_ data: Data) -> Data { SecurityService.encryptWithKey(data, using: oldKey) ?? data }
    private static func sealed(_ text: String) -> String { sealed(Data(text.utf8)).base64EncodedString() }

    private static func oldClips(file: String) -> [OldClip] {
        let hash = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
        func text(_ id: String, _ text: String, isLeftPlain: Bool = false) -> OldClip {
            OldClip(id: id, type: "public.utf8-plain-text", kind: "text", data: Data(text.utf8), text: text, isLeftPlain: isLeftPlain)
        }
        return [
            text("text", "a clip of an older Deck 你好"), text("", "a clip without an id"),
            text("plain", "saved plain while there was no key", isLeftPlain: true), text("hash", hash, isLeftPlain: true),
            OldClip(
                id: "styled hash", type: "public.rtf", kind: "richText", data: Data("{\\rtf1\\ansi {\\b da39a3ee5e6b4b0d3255bfef95601890afd80709}}".utf8),
                text: "da39a3ee5e6b4b0d3255bfef95601890afd80709", isLeftPlain: true),
            OldClip(id: "file", type: "public.file-url", kind: "file", data: Data("/tmp/a.txt\n/tmp/b.txt".utf8), text: "a.txt b.txt"),
            OldClip(id: "picture", type: "public.png", kind: "image", data: picture, text: "", preview: Data([1, 2])),
            OldClip(id: "plain picture", type: "public.png", kind: "image", data: picture, text: "", preview: Data([3]), isLeftPlain: true),
            OldClip(id: "large", type: "public.png", kind: "image", data: Data(), text: "", preview: Data([4, 5]), file: file)
        ]
    }

    /// Writes the database and the files of a version, with its columns, its search index and its triggers.
    private static func makeOldHistory(
        manager: DeckSQLManager, version: Int, isProtected: Bool, hasFile: Bool = true
    ) throws -> [OldClip] {
        manager.closeReadOnlyDatabase()
        manager.syncOnDBQueue {
            manager.finalizeCachedStatements()
            (manager.db, manager.table) = (nil, nil)
        }
        let path = manager.databasePaths(for: manager.getStorageDirectory()).dbPath
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        try? FileManager.default.removeItem(at: folder)
        let file = folder.appendingPathComponent("Blobs/large" + (isProtected ? ".enc" : ""))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (isProtected ? sealed(largePicture) : largePicture).write(to: file)

        var columns = [
            "id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL", "unique_id TEXT NOT NULL", "type TEXT NOT NULL", "item_type TEXT NOT NULL",
            "data BLOB NOT NULL", "preview_data BLOB", "timestamp INTEGER NOT NULL", "app_path TEXT NOT NULL", "app_name TEXT NOT NULL",
            "search_text TEXT NOT NULL", "content_length INTEGER NOT NULL", "tag_id INTEGER NOT NULL DEFAULT (-1)", "blob_path TEXT"
        ]
        for (since, column) in [
            (3, "is_temporary INTEGER NOT NULL DEFAULT 0"), (4, "source_anchor TEXT"), (5, "is_encrypted INTEGER NOT NULL DEFAULT 0"),
            (6, "custom_title TEXT"), (7, "received_from_lan INTEGER NOT NULL DEFAULT 0"), (10, "clipboard_representations BLOB")
        ] where version >= since { columns.append(column) }
        let db = try Connection(path)
        try db.run("CREATE TABLE ClipboardHistory (\(columns.joined(separator: ", ")))")
        if version >= 2 {
            try db.run("CREATE TABLE ClipboardHistory_embedding (id INTEGER PRIMARY KEY NOT NULL, text_hash TEXT NOT NULL, embedding BLOB NOT NULL)")
        }
        let indexed = ["search_text", "app_name"] + (version >= 6 ? ["custom_title"] : [])
        func values(_ row: String) -> String { indexed.map { "\(row).\($0)" }.joined(separator: ", ") }
        let names = indexed.joined(separator: ", ")
        let add = "INSERT INTO ClipboardHistory_fts(rowid, \(names)) VALUES (new.id, \(values("new")));"
        let remove = "INSERT INTO ClipboardHistory_fts(ClipboardHistory_fts, rowid, \(names)) VALUES ('delete', old.id, \(values("old")));"
        try db.execute("""
            CREATE VIRTUAL TABLE ClipboardHistory_fts USING fts5(\(names), content='ClipboardHistory', content_rowid='id');
            CREATE TRIGGER ClipboardHistory_ai AFTER INSERT ON ClipboardHistory BEGIN \(add) END;
            CREATE TRIGGER ClipboardHistory_ad AFTER DELETE ON ClipboardHistory BEGIN \(remove) END;
            CREATE TRIGGER ClipboardHistory_au AFTER UPDATE ON ClipboardHistory BEGIN \(remove) \(add) END;
            PRAGMA user_version = \(version);
            """)

        if version >= 2, isProtected {
            // A damaged one is no reason to keep a history from being restored or decrypted.
            let damaged = Data(repeating: 7, count: 60)
            try db.run(
                "INSERT INTO ClipboardHistory_embedding (id, text_hash, embedding) VALUES (1, ?, ?)",
                "enc:" + damaged.base64EncodedString(), damaged.datatypeValue)
        }

        let clips = oldClips(file: file.path).filter { hasFile || $0.file == nil }
        for (index, clip) in clips.enumerated() {
            let isSealed = isProtected && !clip.isLeftPlain
            func value(_ data: Data) -> Binding? { (isSealed ? sealed(data) : data).datatypeValue }
            // The name of the app was not encrypted before 1.1.5. Such clips are still in histories of later versions.
            let app = isSealed && version >= 3 && index > 0 ? sealed("App") : "App"
            var row: [(String, Binding?)] = [
                ("unique_id", clip.id), ("type", clip.type), ("item_type", clip.kind), ("data", value(clip.data)),
                ("preview_data", clip.preview.flatMap(value)), ("timestamp", Int64(100 + index)), ("app_path", "/Applications/App.app"),
                ("app_name", app), ("search_text", isSealed ? sealed(clip.text) : clip.text),
                ("content_length", Int64(clip.file == nil ? clip.data.count : largePicture.count)), ("blob_path", clip.file)
            ]
            if version >= 5 { row.append(("is_encrypted", isProtected ? Int64(1) : 0)) }
            if version >= 6, clip.id == "text" { row.append(("custom_title", isSealed ? sealed("Title") : "Title")) }
            if version >= 10, clip.id == "text" { row.append(("clipboard_representations", value(Data("other".utf8)))) }
            try db.run(
                "INSERT INTO ClipboardHistory (\(row.map(\.0).joined(separator: ", "))) VALUES (\(row.map { _ in "?" }.joined(separator: ", ")))",
                row.map(\.1))
        }
        return clips
    }

    private static func problemsOfUpdate(
        manager: DeckSQLManager, version: Int, isProtected: Bool, access: KeyAccess
    ) async throws -> [String] {
        var problems: [String] = []
        func expect(_ condition: Bool, _ problem: String) { if !condition { problems.append(problem) } }

        let clips = try makeOldHistory(manager: manager, version: version, isProtected: isProtected)
        let library = TemplateLibrary(name: "Replies")
        let reply = clip("reply", 1)
        // Up to 1.4.6 the templates were in the preferences.
        DeckUserDefaults.templateLibraries = [library]
        DeckUserDefaults.templateItemIndices = []
        DeckUserDefaults.templateItemsStorageVersion = 0
        DeckUserDefaults.storage.set(try JSONEncoder().encode([TemplateItem(from: reply, libraryId: library.id)]), forKey: PrefKey.templateItems.rawValue)

        // The first launch.
        MemOptIsolation.isProtected = isProtected
        IsolatedKeychain.setLocked(false)
        SecurityService.shared.resetAuthentication()
        SecurityService.historyKey.askAgain()
        (IsolatedKeychain["history.own"], IsolatedKeychain["history.is-ours"]) = (nil, access == .own ? Data() : nil)
        IsolatedKeychain["history"] = oldKey.withUnsafeBytes { Data($0) }
        IsolatedKeychain.setLocked(access == .locked)
        let answer = DispatchSemaphore(value: 0)
        IsolatedKeychain.setPerson {
            if access == .late { answer.wait() }
            return access != .refused
        }
        let questions = IsolatedKeychain.questions
        let untouched = try stored(manager)
        expect(manager.reinitialize(), "the history did not open")
        let launch = Task { _ = await SecurityService.prepareKey() }
        TemplateLibraryService.shared.loadAll()
        let copy: Task<Int64, Never>
        if isProtected, access == .refused || access == .locked {
            await launch.value
            expect(await shown(manager).isEmpty, "something is shown without the key")
            expect(await manager.insert(item: clip("unsaved", 900), scheduleSemanticEmbedding: false) == -1, "a copy was saved without the key")
            expect(try stored(manager) == untouched, "clips were changed without the key")
            expect(TemplateLibraryService.shared.items.isEmpty && DeckUserDefaults.legacyTemplateItemsBlob != nil, "the templates were given up")
            IsolatedKeychain.setLocked(false)
            IsolatedKeychain.setPerson { true }
            expect(await SecurityService.requestKey() != nil, "there is no key after the person allowed it")
            copy = Task { await manager.insert(item: clip("copy", 901), scheduleSemanticEmbedding: false) }
        } else {
            copy = Task { await manager.insert(item: clip("copy", 901), scheduleSemanticEmbedding: false) }
            try await Task.sleep(for: .milliseconds(20))
            if access == .late { expect(try stored(manager) == untouched, "clips were changed before the answer") }
            answer.signal()
            await launch.value
        }
        expect(await copy.value > 0, "the first copy was lost")
        let expected = isProtected ? [KeyAccess.own: 0, .allowed: 1, .refused: 2, .late: 1, .locked: 1][access] : 0
        expect(IsolatedKeychain.questions - questions == expected, "asked \(IsolatedKeychain.questions - questions) times")
        await expectAll(clips, of: manager, version: version, mark: isProtected, into: &problems)
        if isProtected {
            let text = try stored(manager)
            expect(!text.contains { $0.contains("older Deck") || $0.contains("copy") }, "an encrypted clip is stored plain")

            // The next launch asks nobody.
            IsolatedKeychain.setPerson { false }
            SecurityService.shared.resetAuthentication()
            expect(manager.reinitialize(), "the history did not open again")
            await expectAll(clips, of: manager, version: version, mark: true, into: &problems)
            expect(IsolatedKeychain.questions - questions == expected, "asked again at the next launch")

            problems += await problemsWithoutKey(manager: manager, clips: clips, version: version)
        }
        expect(TemplateLibraryService.shared.items.map(\.searchText) == ["reply"], "the templates are gone")
        return problems
    }

    /// 1.4.8 and 1.4.9 opened encrypted histories of 1.1.9 and older without marking their clips, and did not decrypt those when security
    /// mode was turned off.
    private static func problemsOfWrongMarks(manager: DeckSQLManager) async throws -> [String] {
        var problems: [String] = []
        for isStillOn in [true, false] {
            let clips = try makeOldHistory(manager: manager, version: 10, isProtected: true)
            let db = try Connection(manager.databasePaths(for: manager.getStorageDirectory()).dbPath)
            // Without its search index as well: that is made anew at every launch, and must not keep the history from opening.
            try db.execute("UPDATE ClipboardHistory SET is_encrypted = 0; DROP TABLE ClipboardHistory_fts")
            MemOptIsolation.isProtected = isStillOn
            IsolatedKeychain.setPerson { true }
            IsolatedKeychain["history"] = oldKey.withUnsafeBytes { Data($0) }
            IsolatedKeychain["history.own"] = nil
            SecurityService.shared.resetAuthentication()
            guard manager.reinitialize(), await manager.insert(item: clip("copy", 901), scheduleSemanticEmbedding: false) > 0 else {
                return ["a history with wrong marks did not open"]
            }
            if isStillOn {
                await expectAll(clips, of: manager, version: 10, mark: true, into: &problems)
            } else {
                // Turning security mode on and off again brings them back.
                if await !setEncryption(true, manager: manager) { problems.append("security mode cannot be turned on") }
                MemOptIsolation.isProtected = true
            }
            problems += await problemsWithoutKey(manager: manager, clips: clips, version: 10)
        }
        return problems.map { "wrong marks: \($0)" }
    }

    /// The history is gone and there is only the encrypted backup of an older version. It takes the place of the history with its own
    /// key, and not with another one.
    private static func problemsOfBackup(manager: DeckSQLManager, version: Int, hasFile: Bool) async throws -> [String] {
        var problems: [String] = []
        let clips = try makeOldHistory(manager: manager, version: version, isProtected: true, hasFile: hasFile)
        let paths = manager.databasePaths(for: manager.getStorageDirectory())
        let files = URL(fileURLWithPath: paths.dbPath).deletingLastPathComponent().appendingPathComponent("Blobs").path
        try FileManager.default.moveItem(atPath: paths.dbPath, toPath: paths.backupPath)
        try FileManager.default.moveItem(atPath: files, toPath: manager.recoveryBlobsBackupPath(for: paths.backupPath))
        (MemOptIsolation.isProtected, MemOptIsolation.isRecoveryBackupEnabled) = (true, true)
        IsolatedKeychain.setPerson { true }
        // Before 1.2.0 rows had no mark, so that without a file nobody can tell another key from a plain backup.
        for isRight in version >= 5 || hasFile ? [false, true] : [true] {
            IsolatedKeychain["history.own"] = nil
            IsolatedKeychain["history"] = isRight ? oldKey.withUnsafeBytes { Data($0) } : Data(repeating: 1, count: 32)
            SecurityService.shared.resetAuthentication()
            _ = await SecurityService.requestKey()
            let isOpen = manager.reinitialize()
            if isOpen != isRight { problems.append(isRight ? "it was not restored" : "it was restored with another key") }
        }
        guard problems.isEmpty else { return problems }
        if await manager.insert(item: clip("copy", 901), scheduleSemanticEmbedding: false) <= 0 { problems.append("a copy was lost") }
        await expectAll(clips, of: manager, version: version, mark: true, into: &problems)

        // The export says so when clips do not open, rather than writing down what is stored.
        IsolatedKeychain["history.own"] = nil
        IsolatedKeychain["history"] = Data(repeating: 1, count: 32)
        SecurityService.shared.resetAuthentication()
        if (try? await manager.fetchExportRowsBeforeCursor(limit: 1)) != nil { problems.append("clips that do not open were exported") }
        MemOptIsolation.isRecoveryBackupEnabled = false
        return problems
    }

    /// Turns security mode off, and takes the key away for good.
    private static func problemsWithoutKey(manager: DeckSQLManager, clips: [OldClip], version: Int) async -> [String] {
        IsolatedKeychain.setPerson { true }
        guard await setEncryption(false, manager: manager) else { return ["security mode cannot be turned off"] }
        MemOptIsolation.isProtected = false
        (IsolatedKeychain["history"], IsolatedKeychain["history.own"]) = (nil, nil)
        SecurityService.shared.resetAuthentication()
        var problems: [String] = []
        await expectAll(clips, of: manager, version: version, mark: false, into: &problems)
        return problems.map { "after security mode was turned off: \($0)" }
    }

    private static func expectAll(_ clips: [OldClip], of manager: DeckSQLManager, version: Int, mark: Bool, into problems: inout [String]) async {
        func expect(_ condition: Bool, _ problem: String) { if !condition { problems.append(problem) } }
        let items = await shown(manager)
        expect(items.count == clips.count + 1, "\(items.count) clips instead of \(clips.count + 1)")
        expect(Set(items.map(\.searchText)) == Set(clips.map(\.text) + ["copy"]), "other texts are shown")
        expect(items.allSatisfy { $0.appName == "App" }, "other names of apps are shown")
        if version >= 6 { expect(items.contains { $0.customTitle == "Title" }, "the title is gone") }
        let full: [ClipboardItem] = await manager.fetchAll(limit: 100, loadFullData: true)
        let exported = try? await manager.fetchExportRowsBeforeCursor(limit: 100).rows
        expect(exported != nil, "the history cannot be exported")
        for clip in clips {
            let data = clip.file == nil ? clip.data : largePicture
            let name = clip.id.isEmpty ? "the clip without an id" : clip.id
            expect(full.first { $0.uniqueId == clip.id || clip.id.isEmpty && $0.searchText == clip.text }?.resolvedData() == data, "the data of \(name) is wrong")
            if let exported { expect(exported.contains { $0.data == data && $0.searchText == clip.text }, "the export of \(name) is wrong") }
            if !clip.id.isEmpty {
                let payload = try? await manager.historyPayload(clip.id)
                expect(payload?.data == data, "\(name) is wrong on other devices")
            }
        }
        if version >= 10 { expect(full.first { $0.uniqueId == "text" }?.resolvedRepresentationData() == Data("other".utf8), "other formats are gone") }
        expect(await manager.searchWithRegex(pattern: "older Deck", limit: 5).count == 1, "the search does not find a clip")
        let wrong = await manager.withDBAsync { try manager.db?.scalar("SELECT COUNT(*) FROM ClipboardHistory WHERE is_encrypted <> \(mark ? 1 : 0)") as? Int64 }
        expect(wrong == 0, "clips have the wrong mark")
        let schema = await manager.withDBAsync { try manager.db?.scalar("PRAGMA user_version") as? Int64 }
        expect(schema == 10, "the history stays at an old version")
    }

    private static func clip(_ text: String, _ timestamp: Int64) -> ClipboardItem {
        ClipboardItem(
            pasteboardType: .string, data: Data(text.utf8), previewData: nil, timestamp: timestamp, appPath: "", appName: "App",
            searchText: text, contentLength: text.utf8.count, uniqueId: text, itemType: .text
        )
    }

    private static func shown(_ manager: DeckSQLManager) async -> [ClipboardItem] {
        await manager.preparePresentationItems(await manager.fetchListPage(limit: 100, cursor: nil)) ?? []
    }

    /// What is in the file, past every part of Deck.
    private static func stored(_ manager: DeckSQLManager) throws -> [String] {
        let db = try Connection(manager.databasePaths(for: manager.getStorageDirectory()).dbPath, readonly: true)
        return try db.prepare("SELECT CAST(data AS TEXT), hex(data), hex(preview_data), search_text, app_name FROM ClipboardHistory ORDER BY id")
            .map { row in row.map { $0.map { "\($0)" } ?? "" }.joined(separator: "\n") }
    }
}
#endif
