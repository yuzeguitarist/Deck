// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import CryptoKit
import Foundation
import SQLite3

extension MemOptBenchmark {
    struct LCG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            return state
        }
        mutating func int(_ upper: Int) -> Int {
            Int(next() % UInt64(upper))
        }
    }

    enum Corpus {
        static let version = 1
        static let count = 1_500
        static let baseTimestamp: Int64 = 1_700_000_000_000

        static func makeItems() -> [ClipboardItem] {
            var rng = LCG(state: 0xDEC0_0050)
            let words = [
                "clipboard", "history", "window", "swift", "memory", "search", "panel",
                "token", "buffer", "index", "query", "result", "cache", "row", "table"
            ]
            let apps = ["Safari", "Notes", "Xcode", "Terminal", "Finder"]
            var items: [ClipboardItem] = []
            items.reserveCapacity(count)
            for index in 0..<count {
                let planted = plant(index)
                let text: String
                let title: String?
                if let planted {
                    text = planted.text
                    title = planted.title
                } else if index % 37 == 0 {
                    text = filler(&rng, words: words, length: 48 * 1024, salt: index)
                    title = nil
                } else {
                    text = filler(&rng, words: words, length: 700 + (index % 19) * 90, salt: index)
                    title = nil
                }
                let data = Data(text.utf8)
                let app = apps[index % apps.count]
                items.append(ClipboardItem(
                    pasteboardType: .string,
                    data: data,
                    previewData: nil,
                    timestamp: baseTimestamp - Int64(index),
                    appPath: "/Applications/\(app).app",
                    appName: app,
                    customTitle: title,
                    searchText: text,
                    contentLength: data.count,
                    uniqueId: String(format: "memopt-%06d", index),
                    itemType: .text
                ))
            }
            return items
        }

        private static func plant(_ index: Int) -> (text: String, title: String?)? {
            if index % 50 == 0 {
                let title = (index % 100 == 0) ? "Pinned alphaneedle" : nil
                return ("Project alphaneedle note \(index) kept for clipboard search", title)
            }
            if index % 53 == 0 {
                return ("A banana smoothie recipe with milk oats and honey \(index)", nil)
            }
            if index % 59 == 0 {
                return ("香蕉牛奶冰沙的做法和配料 \(index)", nil)
            }
            return nil
        }

        private static func filler(_ rng: inout LCG, words: [String], length: Int, salt: Int) -> String {
            var text = "item \(salt)"
            while text.utf8.count < length {
                text.append(" ")
                text.append(words[rng.int(words.count)])
            }
            if text.count > length {
                text = String(text.prefix(length))
            }
            return text
        }
    }

    struct FixtureMarker: Codable {
        var version: Int
        var count: Int
        var persistence: String
    }

    @MainActor
    static func buildFixture(manager: DeckSQLManager, dbPath: String, active: MemOptIsolation.Active) async throws {
        let counts = dbCounts(dbPath)
        guard counts.items == 0 else {
            throw BenchError("fixture build requires an empty database")
        }
        print("MEMOPT_PROGRESS insert \(Corpus.count)")
        let items = Corpus.makeItems()
        for (offset, item) in items.enumerated() {
            let id = await manager.insert(item: item, scheduleSemanticEmbedding: false)
            if id <= 0 {
                throw BenchError("insert failed at \(offset)")
            }
            if offset % 250 == 0 {
                print("MEMOPT_PROGRESS inserted \(offset)")
            }
        }
        print("MEMOPT_PROGRESS wait-embeddings")
        manager.reinitialize()
        let ready = await waitForEmbeddings(dbPath: dbPath, timeout: 900)
        if !ready {
            let left = dbCounts(dbPath)
            throw BenchError("embeddings did not finish items=\(left.items) embedded=\(left.embedded)")
        }
        print("MEMOPT_PROGRESS vacuum")
        let vacuumed = await manager.vacuumNow(reason: "memopt-fixture")
        if !vacuumed {
            throw BenchError("fixture vacuum failed")
        }
        let persistence = try persistenceDigest(dbPath: dbPath)
        let fixtureDir = URL(fileURLWithPath: active.fixture, isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureDir, withIntermediateDirectories: true)
        let destination = fixtureDir.appendingPathComponent("Deck.sqlite3")
        for suffix in ["", "-wal", "-shm"] {
            let sourceURL = URL(fileURLWithPath: dbPath + suffix)
            let destinationURL = URL(fileURLWithPath: destination.path + suffix)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            if FileManager.default.fileExists(atPath: sourceURL.path) {
                try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
            }
        }
        let integrity = try RawSQLite.integrityDescription(path: destination.path)
        if integrity != "ok" {
            throw BenchError("fixture integrity check returned \(integrity)")
        }
        let marker = FixtureMarker(version: Corpus.version, count: Corpus.count, persistence: persistence)
        let markerData = try JSONEncoder().encode(marker)
        try markerData.write(to: fixtureDir.appendingPathComponent("marker.json"))
        print("MEMOPT_FIXTURE \(destination.path) persistence=\(persistence)")
    }

    @MainActor
    static func prepareFixture(
        manager: DeckSQLManager, dbPath: String, active: MemOptIsolation.Active
    ) async throws -> FixtureMarker {
        let markerURL = URL(fileURLWithPath: active.fixture, isDirectory: true).appendingPathComponent("marker.json")
        let marker = try JSONDecoder().decode(FixtureMarker.self, from: Data(contentsOf: markerURL))
        guard marker.version == Corpus.version, marker.count == Corpus.count else {
            throw BenchError("fixture marker mismatch")
        }
        manager.reinitialize()
        let counts = dbCounts(dbPath)
        guard counts.items == Corpus.count else {
            throw BenchError("fixture item count \(counts.items) != \(Corpus.count)")
        }
        let ready = await waitForEmbeddings(dbPath: dbPath, timeout: 60)
        if !ready {
            let left = dbCounts(dbPath)
            throw BenchError("embeddings did not finish items=\(left.items) embedded=\(left.embedded)")
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        return marker
    }

    struct DBCounts {
        var items: Int64
        var embedded: Int64
    }

    static func dbCounts(_ path: String) -> DBCounts {
        guard let db = RawSQLite(path: path) else {
            return DBCounts(items: 0, embedded: 0)
        }
        let items = db.int64("SELECT COUNT(*) FROM ClipboardHistory") ?? 0
        let embedded = db.int64("SELECT COUNT(*) FROM ClipboardHistory_embedding") ?? 0
        return DBCounts(items: items, embedded: embedded)
    }

    static func hashColumns(_ stmt: OpaquePointer?, count: Int32, into hasher: inout SHA256) {
        for column in 0..<count {
            let type = sqlite3_column_type(stmt, column)
            switch type {
            case SQLITE_INTEGER:
                var value = sqlite3_column_int64(stmt, column).littleEndian
                withUnsafeBytes(of: &value) { hasher.update(bufferPointer: $0) }
            case SQLITE_FLOAT:
                var value = sqlite3_column_double(stmt, column).bitPattern.littleEndian
                withUnsafeBytes(of: &value) { hasher.update(bufferPointer: $0) }
            case SQLITE_TEXT, SQLITE_BLOB:
                if let blob = sqlite3_column_blob(stmt, column) {
                    let size = Int(sqlite3_column_bytes(stmt, column))
                    if size > 0 {
                        hasher.update(data: Data(bytes: blob, count: size))
                    }
                }
            default:
                break
            }
            hasher.update(data: Data([UInt8(type)]))
        }
    }

    static func persistenceDigest(dbPath: String) throws -> String {
        guard let db = RawSQLite(path: dbPath) else {
            throw BenchError("unable to open \(dbPath) for persistence digest")
        }
        var hasher = SHA256()
        try db.stream(
            """
            SELECT id, unique_id, item_type, type, app_name, IFNULL(custom_title, ''),
                   search_text, content_length, data, IFNULL(preview_data, X'')
            FROM ClipboardHistory ORDER BY id
            """
        ) { stmt in
            hasher.update(data: Data("row\n".utf8))
            hashColumns(stmt, count: 10, into: &hasher)
        }
        try db.stream(
            """
            SELECT id, text_hash, embedding
            FROM ClipboardHistory_embedding ORDER BY id
            """
        ) { stmt in
            hasher.update(data: Data("emb\n".utf8))
            hashColumns(stmt, count: 3, into: &hasher)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    final class RawSQLite: @unchecked Sendable {
        nonisolated(unsafe) private var db: OpaquePointer?

        init?(path: String) {
            let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
            guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK else {
                return nil
            }
            sqlite3_busy_timeout(db, 5_000)
        }

        deinit {
            sqlite3_close(db)
        }

        static func integrityDescription(path: String) throws -> String {
            guard let db = RawSQLite(path: path) else {
                throw BenchError("unable to open \(path) for integrity check")
            }
            return db.text("PRAGMA integrity_check") ?? "unavailable"
        }

        func text(_ sql: String) -> String? {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            guard let cString = sqlite3_column_text(stmt, 0) else { return nil }
            return String(cString: cString)
        }

        func int64(_ sql: String) -> Int64? {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            return sqlite3_column_int64(stmt, 0)
        }

        func stream(_ sql: String, _ row: (OpaquePointer?) -> Void) throws {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw BenchError("prepare failed: \(sql)")
            }
            defer { sqlite3_finalize(stmt) }
            while true {
                let status = sqlite3_step(stmt)
                if status == SQLITE_ROW {
                    row(stmt)
                } else if status == SQLITE_DONE {
                    return
                } else {
                    throw BenchError("step failed \(status)")
                }
            }
        }
    }
}
#endif
