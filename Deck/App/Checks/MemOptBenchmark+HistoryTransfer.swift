// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import Foundation
@preconcurrency import SQLite

extension MemOptBenchmark {
    @MainActor
    static func checkHistoryTransfer(manager: DeckSQLManager, storage: String) async throws {
        let store = DeckDataStore.shared
        let url = URL(fileURLWithPath: storage).appendingPathComponent("history.json")
        defer { try? FileManager.default.removeItem(at: url) }
        let timestamp = Int64(Date().timeIntervalSince1970)
        func clip(_ text: String, at time: Int64, tag: Int = -1, title: String? = nil) -> ClipboardItem {
            ClipboardItem(
                pasteboardType: .string, data: Data(text.utf8), previewData: nil, timestamp: time,
                appPath: "", appName: "Notes", customTitle: title, searchText: text, contentLength: text.utf16.count, tagId: tag
            )
        }
        func save(_ text: String, at time: Int64, tag: Int = -1, title: String? = nil) async throws {
            let item = clip(text, at: time, tag: tag, title: title)
            guard await manager.insert(item: item, scheduleSemanticEmbedding: false) > 0 else {
                throw BenchError("history transfer fixture did not persist")
            }
        }
        func restore() async throws -> Int {
            try await withCheckedThrowingContinuation { continuation in
                DataExportService.shared.importData(from: url) { continuation.resume(with: $0) }
            }
        }
        func export() async throws {
            let _: URL = try await withCheckedThrowingContinuation { continuation in
                DataExportService.shared.exportData(to: url) { continuation.resume(with: $0) }
            }
        }

        func execute(_ sql: String) async throws {
            try await manager.asyncOnDBQueue {
                guard let db = manager.db else { throw BenchError("missing test database") }
                try db.execute(sql)
            }
        }

        let foreignKeys = try await manager.asyncOnDBQueue {
            guard let db = manager.db else { throw BenchError("missing test database") }
            return db.foreignKeys
        }
        try await execute("""
            PRAGMA foreign_keys=ON;
            CREATE TEMP TABLE parent(id INTEGER PRIMARY KEY);
            CREATE TEMP TABLE dependent(id INTEGER REFERENCES parent(id) DEFERRABLE INITIALLY DEFERRED);
            CREATE TEMP TRIGGER rejectAtCommit AFTER INSERT ON ClipboardHistory
            BEGIN INSERT INTO dependent VALUES(NEW.id); END;
            """)
        let rejected = await manager.insert(item: clip("commit fails", at: timestamp), scheduleSemanticEmbedding: false)
        let saved = await store.getCount()
        try await execute("DROP TRIGGER rejectAtCommit; DROP TABLE dependent; DROP TABLE parent")
        try await manager.asyncOnDBQueue { manager.db?.foreignKeys = foreignKeys }
        if rejected > 0 || saved != 0 { throw BenchError("an uncommitted clip was reported saved with id \(rejected), count \(saved)") }

        let batch = ["batch one", "batch two"].map { clip($0, at: timestamp) }
        let ids = await manager.insertBatch(batch)
        guard ids.count == batch.count, await store.fetchRecent(count: batch.count).compactMap(\.id) == ids.reversed() else {
            throw BenchError("batch did not return committed rows in input order")
        }
        await store.clearAll()
        var failures: [String] = []
        let texts = (0...200).map { "Entry \($0) \"items\": [ { } ] \\ \u{2028}" }
        for text in texts { try await save(text, at: timestamp) }
        try await export()
        await store.clearAll()
        _ = try await restore()
        if await store.fetchRecent(count: texts.count).map(\.searchText) != texts.reversed() {
            failures.append("history order changed across a timestamp tie")
        }

        // A file can be edited in place after its identities have been indexed.
        // Never apply one row's content under another row's reservation.
        do {
            let copy = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: copy) }
            try FileManager.default.copyItem(at: url, to: copy)
            let archive = try DataExportService.Archive.read(from: copy)
            guard let first = archive.entries.first,
                  let position = try Data(contentsOf: copy).range(of: Data(first.uniqueId.utf8)) else {
                throw BenchError("missing indexed clip")
            }
            // The quote after the page boundary belongs to a string, as do the closing braces.
            var framed = Data(#"{"extra":[{"items":[]}],"it\u0065ms":[{"note":""#.utf8)
            framed.append(Data(repeating: UInt8(ascii: "a"), count: Int(getpagesize()) - framed.count - 1))
            framed.append(contentsOf: #"\"}]}", "#.utf8)
            let row = try JSONEncoder().encode(first.read())
            framed.append(row.dropFirst())
            framed.append(contentsOf: #"],"version":1,"exportDate":"2026-01-03T02:03:04Z"}"#.utf8)
            let split = copy.appendingPathExtension("json")
            defer { try? FileManager.default.removeItem(at: split) }
            try framed.write(to: split)
            let indexed = try DataExportService.Archive.read(from: split)
            guard indexed.entries.count == 1, try indexed.entries.first?.read().uniqueId == first.uniqueId else {
                throw BenchError("a string crossing a read boundary changed the row index")
            }

            let writer = try FileHandle(forWritingTo: copy)
            try writer.seek(toOffset: UInt64(position.lowerBound))
            try writer.write(contentsOf: Data(repeating: UInt8(ascii: "x"), count: position.count))
            try writer.close()
            if (try? first.read()) != nil { failures.append("a changed archive identity was accepted") }
        }

        let survivor = "present before a failed import"
        await store.clearAll()
        try await save(survivor, at: timestamp)
        guard let newest = texts.last else { throw BenchError("missing tie fixture") }
        try await save(newest, at: timestamp + 1, tag: DeckTag.importantTagId, title: "Kept on this Mac")
        _ = try await restore()
        let merged = await store.fetchRecent(count: texts.count + 1)
        if merged.map(\.searchText) != Array(texts.reversed()) + [survivor] {
            failures.append("a matching row changed the restored order")
        }
        if let match = merged.first(where: { $0.searchText == newest }),
           match.tagId != DeckTag.importantTagId || match.customTitle != "Kept on this Mac" {
            failures.append("merge discarded local metadata")
        }

        await store.clearAll()
        try await save(survivor, at: timestamp)
        try await save(newest, at: timestamp + 1, tag: DeckTag.importantTagId, title: "Kept on this Mac")
        try await execute("""
            CREATE TRIGGER rejectReplacement BEFORE INSERT ON ClipboardHistory
            WHEN NEW.search_text LIKE 'Entry \(texts.count - 1) %'
            BEGIN SELECT RAISE(ROLLBACK, 'transaction cancelled'); END;
            """)
        do {
            _ = try await restore()
            failures.append("transaction rollback was ignored")
        } catch {
            if await store.fetchRecent(count: 3).map(\.searchText) != [newest, survivor] {
                failures.append("retry after rollback changed an existing row")
            }
        }
        try await execute("DROP TRIGGER rejectReplacement")
        await store.clearAll()
        try await save(survivor, at: timestamp)
        try await execute("""
            CREATE TRIGGER rejectLast BEFORE INSERT ON ClipboardHistory
            WHEN (SELECT count(*) FROM ClipboardHistory) = \(texts.count)
            BEGIN SELECT RAISE(ABORT, 'destination rejected a row'); END;
            """)
        do {
            _ = try await restore()
            failures.append("database failure was ignored")
        } catch {
            if await store.fetchRecent(count: 2).map(\.searchText) != [survivor] {
                failures.append("database failure left a partial restore")
            }
        }
        try await execute("DROP TRIGGER rejectLast")

        let blobID = UUID().uuidString
        let original = Data(repeating: 1, count: Const.largeBlobThreshold + 1)
        let replacement = Data(repeating: 2, count: original.count)
        func saveBlob(_ bytes: Data) async throws {
            let item = ClipboardItem(
                pasteboardType: .deckUnsupported, data: bytes, previewData: nil, timestamp: timestamp,
                appPath: "", appName: "Notes", searchText: "binary", contentLength: bytes.count, uniqueId: blobID
            )
            guard await manager.insert(item: item, scheduleSemanticEmbedding: false) > 0 else {
                throw BenchError("blob fixture did not persist")
            }
        }
        await store.clearAll()
        try await saveBlob(replacement)
        try await save("last", at: timestamp + 1)
        try await export()
        await store.clearAll()
        try await saveBlob(original)
        let files = FileManager.default
        guard let oldPath = try await manager.fetchExportRowsBeforeCursor().rows.first?.blobPath else {
            throw BenchError("blob fixture was stored inline")
        }
        let directory = (oldPath as NSString).deletingLastPathComponent
        let before = try Set(files.contentsOfDirectory(atPath: directory))
        try await execute("""
            CREATE TRIGGER rejectAfterBlob BEFORE INSERT ON ClipboardHistory WHEN NEW.search_text = 'last'
            BEGIN SELECT RAISE(ABORT, 'after publishing the blob'); END;
            """)
        do {
            _ = try await restore()
            failures.append("a row after a blob could not abort the import")
        } catch {
            let rows = try await manager.fetchExportRowsBeforeCursor().rows
            let after = try Set(files.contentsOfDirectory(atPath: directory))
            if rows.count != 1 || rows.first?.data != original || rows.first?.blobPath != oldPath || after != before {
                failures.append("failed import changed the live blob or leaked its replacement")
            }
        }
        try await execute("DROP TRIGGER rejectAfterBlob")
        _ = try await restore()
        let imported = try await manager.fetchExportRowsBeforeCursor().rows
        if imported.last?.data != replacement || files.fileExists(atPath: oldPath) {
            failures.append("successful import did not replace the old blob")
        }

        // More than one export page shares a timestamp. The oldest row also exceeds the former
        // 200 MiB limit once the exporter encodes the text and its Base64 representation.
        await store.clearAll()
        let largeSize = 88 * 1024 * 1024
        try await save(String(repeating: "a", count: largeSize), at: timestamp - 1)
        for text in texts { try await save(text, at: timestamp) }
        try await export()
        await store.clearAll()
        do {
            let count = try await restore()
            let rows = await store.fetchRecent(count: count)
            if count != texts.count + 1 || rows.last?.completeSearchText?.utf8.count != largeSize {
                failures.append("a valid export lost its largest row")
            }
            if rows.prefix(texts.count).map(\.searchText) != texts.reversed() {
                failures.append("large archive changed the order of tied rows")
            }
        } catch {
            failures.append("valid export rejected with \(error) after \(await store.getCount()) rows")
        }

        await store.clearAll()
        try await save(survivor, at: timestamp)
        let handle = try FileHandle(forWritingTo: url)
        let size = try handle.seekToEnd()
        try handle.truncate(atOffset: size - 4)
        try handle.close()
        do {
            _ = try await restore()
            failures.append("incomplete export succeeded")
        } catch {
            if await store.fetchRecent(count: 2).map(\.searchText) != [survivor] {
                failures.append("failed import changed the original history")
            }
        }
        guard failures.isEmpty else { throw BenchError(failures.joined(separator: ", ")) }
    }
}
#endif
