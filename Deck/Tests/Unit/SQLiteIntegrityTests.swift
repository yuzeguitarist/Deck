import Foundation
import SQLite3
import Testing

/// Reproduces the failure where a damaged vector index made the whole history
/// look corrupt and triggered a destructive restore from an older backup.
@Suite("SQLite integrity and derived-index salvage")
struct SQLiteIntegrityTests {
    nonisolated private static let vecPrefix = "ClipboardHistory_embedding_vec"
    nonisolated private static let isDerived: @Sendable (String) -> Bool = { $0.hasPrefix(vecPrefix) }

    // MARK: Fixture

    private final class TempDatabase {
        let directory: URL
        let url: URL

        init() throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("deck-integrity-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            url = directory.appendingPathComponent("Deck.sqlite3")
        }

        deinit { try? FileManager.default.removeItem(at: directory) }

        func open() throws -> OpaquePointer {
            var db: OpaquePointer?
            guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
                throw SQLiteIntegrity.SQLiteError(code: SQLITE_CANTOPEN, message: "open failed")
            }
            return db
        }
    }

    /// Primary table + a derived table large enough to span many pages, a fake
    /// vec0 virtual-table row (module deliberately not registered) and a cascade
    /// trigger, mirroring Deck's schema shape.
    private func makeFixture() throws -> TempDatabase {
        let fixture = try TempDatabase()
        let db = try fixture.open()
        defer { sqlite3_close(db) }
        let exec = { (sql: String) in try SQLiteIntegrity.exec(db, sql) }
        try exec("PRAGMA page_size = 4096")
        try exec("CREATE TABLE ClipboardHistory (id INTEGER PRIMARY KEY, text TEXT NOT NULL)")
        try exec("CREATE TABLE \(Self.vecPrefix)_4_rowids (rowid INTEGER PRIMARY KEY, id INTEGER, chunk BLOB)")
        try exec("BEGIN")
        for i in 1...400 {
            try exec("INSERT INTO ClipboardHistory (id, text) VALUES (\(i), 'item \(i)')")
            try exec("INSERT INTO \(Self.vecPrefix)_4_rowids (id, chunk) VALUES (\(i), randomblob(200))")
        }
        try exec("COMMIT")
        try exec("""
            CREATE TRIGGER \(Self.vecPrefix)_4_ad AFTER DELETE ON ClipboardHistory BEGIN
              DELETE FROM \(Self.vecPrefix)_4_rowids WHERE id = old.id;
            END
            """)
        _ = deck_sqlite_set_defensive(db, 0)
        try exec("PRAGMA writable_schema = ON")
        try exec("""
            INSERT INTO sqlite_schema (type, name, tbl_name, rootpage, sql) VALUES ('table', '\(Self.vecPrefix)_4', '\(Self.vecPrefix)_4', 0,
              'CREATE VIRTUAL TABLE \(Self.vecPrefix)_4 USING vec0(embedding float[4])')
            """)
        try exec("PRAGMA writable_schema = OFF")
        return fixture
    }

    private func rootPage(of table: String, in fixture: TempDatabase) throws -> Int {
        let db = try fixture.open()
        defer { sqlite3_close(db) }
        return try SQLiteIntegrity.schemaObjects(db).first { $0.name == table }!.rootPage
    }

    /// Overwrites the b-tree page header so SQLite rejects the page.
    private func corruptPage(_ page: Int, in fixture: TempDatabase) throws {
        let handle = try FileHandle(forUpdating: fixture.url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64((page - 1) * 4096))
        try handle.write(contentsOf: Data(repeating: 0xEE, count: 16))
    }

    private func count(_ table: String, _ db: OpaquePointer) throws -> Int {
        Int(try SQLiteIntegrity.strings(db, "SELECT count(*) FROM \(table)").first ?? "") ?? -1
    }

    // MARK: Tests

    @Test("A healthy database reports ok")
    func healthy() throws {
        let fixture = try makeFixture()
        let db = try fixture.open()
        defer { sqlite3_close(db) }
        #expect(SQLiteIntegrity.check(db, isDerived: Self.isDerived) == .ok)
    }

    @Test("Damage confined to the vector index is classified as derived-only")
    func derivedDamageIsClassified() throws {
        let fixture = try makeFixture()
        try corruptPage(try rootPage(of: "\(Self.vecPrefix)_4_rowids", in: fixture), in: fixture)
        let db = try fixture.open()
        defer { sqlite3_close(db) }
        let verdict = SQLiteIntegrity.check(db, isDerived: Self.isDerived)
        #expect(verdict == .derivedOnly(objects: ["\(Self.vecPrefix)_4_rowids"]))
    }

    @Test("Salvage removes the damaged index and keeps every history row")
    func salvageKeepsHistory() throws {
        let fixture = try makeFixture()
        try corruptPage(try rootPage(of: "\(Self.vecPrefix)_4_rowids", in: fixture), in: fixture)
        let db = try fixture.open()
        defer { sqlite3_close(db) }

        // Before salvage the cascade trigger makes ordinary deletes fail.
        #expect(throws: SQLiteIntegrity.SQLiteError.self) {
            try SQLiteIntegrity.exec(db, "DELETE FROM ClipboardHistory WHERE id = 1")
        }

        let removed = try SQLiteIntegrity.dropDerivedObjects(db, isDerived: Self.isDerived)
        #expect(Set(removed) == ["\(Self.vecPrefix)_4_ad", "\(Self.vecPrefix)_4", "\(Self.vecPrefix)_4_rowids"])
        #expect(SQLiteIntegrity.check(db, isDerived: Self.isDerived) == .ok)
        #expect(try count("ClipboardHistory", db) == 400)
        try SQLiteIntegrity.exec(db, "DELETE FROM ClipboardHistory WHERE id = 1")
        #expect(try count("ClipboardHistory", db) == 399)
        #expect(try SQLiteIntegrity.schemaObjects(db).allSatisfy { !Self.isDerived($0.name) })
    }

    @Test("Damage to primary data is reported as corrupt, never as derived")
    func primaryDamageIsCorrupt() throws {
        let fixture = try makeFixture()
        try corruptPage(try rootPage(of: "ClipboardHistory", in: fixture), in: fixture)
        let db = try fixture.open()
        defer { sqlite3_close(db) }
        guard case .corrupt = SQLiteIntegrity.check(db, isDerived: Self.isDerived) else {
            Issue.record("expected .corrupt")
            return
        }
    }

    @Test("Salvage is a no-op on a database without derived objects")
    func salvageNoOp() throws {
        let fixture = try TempDatabase()
        let db = try fixture.open()
        defer { sqlite3_close(db) }
        try SQLiteIntegrity.exec(db, "CREATE TABLE t (x)")
        #expect(try SQLiteIntegrity.dropDerivedObjects(db, isDerived: Self.isDerived).isEmpty)
    }

    @Test("Snapshot of a WAL database with an open reader is complete and verified")
    func walSnapshot() throws {
        let fixture = try makeFixture()
        let writer = try fixture.open()
        defer { sqlite3_close(writer) }
        try SQLiteIntegrity.exec(writer, "PRAGMA journal_mode = WAL")
        let reader = try fixture.open()
        defer { sqlite3_close(reader) }
        try SQLiteIntegrity.exec(reader, "BEGIN")
        _ = try count("ClipboardHistory", reader)  // pins a read snapshot, blocking checkpoints

        try SQLiteIntegrity.exec(writer, "INSERT INTO ClipboardHistory (id, text) VALUES (1000, 'only in WAL')")
        let snapshotURL = fixture.directory.appendingPathComponent("Deck.sqlite3.bak")
        try SQLiteIntegrity.writeVerifiedSnapshot(of: writer, to: snapshotURL)
        try SQLiteIntegrity.exec(reader, "COMMIT")

        var copy: OpaquePointer?
        #expect(sqlite3_open_v2(snapshotURL.path, &copy, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(copy) }
        #expect(try count("ClipboardHistory", copy!) == 401)
    }

    // MARK: Pure classification

    private let schema = [
        SQLiteIntegrity.SchemaObject(type: "table", name: "ClipboardHistory", table: "ClipboardHistory", rootPage: 2, sql: nil),
        SQLiteIntegrity.SchemaObject(type: "index", name: "idx_ts", table: "ClipboardHistory", rootPage: 3, sql: nil),
        SQLiteIntegrity.SchemaObject(type: "table", name: "\(vecPrefix)_4_chunks", table: "\(vecPrefix)_4_chunks", rootPage: 9, sql: nil),
        SQLiteIntegrity.SchemaObject(type: "index", name: "sqlite_autoindex_\(vecPrefix)_4_chunks_1", table: "\(vecPrefix)_4_chunks", rootPage: 10, sql: nil),
    ]

    @Test(arguments: [
        (["ok"], SQLiteIntegrity.Verdict.ok),
        (["*** in database main ***", "Tree 9 page 9: btreeInitPage() returns error code 11"],
         .derivedOnly(objects: ["\(vecPrefix)_4_chunks"])),
        (["Tree 10 page 44 cell 2: invalid page number 999"], .derivedOnly(objects: ["\(vecPrefix)_4_chunks"])),
        (["wrong # of entries in index sqlite_autoindex_\(vecPrefix)_4_chunks_1"], .derivedOnly(objects: ["\(vecPrefix)_4_chunks"])),
        (["Tree 2 page 2: btreeInitPage() returns error code 11"], .corrupt(messages: ["Tree 2 page 2: btreeInitPage() returns error code 11"])),
        (["row 3 missing from index idx_ts"], .corrupt(messages: ["row 3 missing from index idx_ts"])),
        (["Page 77: never used"], .ok),
        (["Page 77: never used", "Tree 2 page 2: bad"], .corrupt(messages: ["Tree 2 page 2: bad"])),
        (["Tree 9 page 9: bad", "Tree 2 page 5: bad"], .corrupt(messages: ["Tree 9 page 9: bad", "Tree 2 page 5: bad"])),
    ])
    func classify(messages: [String], expected: SQLiteIntegrity.Verdict) {
        #expect(SQLiteIntegrity.classify(messages: messages, schema: schema, isDerived: Self.isDerived) == expected)
    }
}
