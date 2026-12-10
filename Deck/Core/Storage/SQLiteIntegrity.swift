// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import SQLite3

/// Integrity checking that can tell a damaged *derived* index (for example the
/// sqlite-vec tables, which are rebuilt from `ClipboardHistory_embedding`) apart
/// from damage to primary data. Only the latter justifies restoring a backup.
nonisolated enum SQLiteIntegrity {
    enum Verdict: Equatable, Sendable {
        case ok
        /// Every reported problem belongs to an object for which `isDerived` is true.
        case derivedOnly(objects: [String])
        case corrupt(messages: [String])
        /// The check itself could not run (busy, I/O error, out of memory).
        /// This says nothing about the file and must never trigger a restore.
        case unavailable(reason: String)
    }

    struct SchemaObject: Equatable, Sendable {
        let type: String
        let name: String
        let table: String
        let rootPage: Int
        let sql: String?
    }

    // MARK: - Classification

    static func classify(
        messages: [String],
        schema: [SchemaObject],
        isDerived: (String) -> Bool
    ) -> Verdict {
        // "Page N: never used" only reports leaked pages (for example after dropping
        // unreadable objects before VACUUM ran); no table content is affected.
        let problems = messages.filter {
            $0 != "ok" && !$0.hasPrefix("*** in database") && !isOrphanPageMessage($0)
        }
        guard !problems.isEmpty else { return .ok }

        var byRootPage: [Int: SchemaObject] = [:]
        var byName: [String: SchemaObject] = [:]
        for object in schema {
            if object.rootPage > 0 { byRootPage[object.rootPage] = object }
            byName[object.name] = object
        }
        func owner(_ object: SchemaObject) -> String { object.table.isEmpty ? object.name : object.table }

        var damaged: [String] = []
        for message in problems {
            guard let objectName = attributedObject(in: message, byRootPage: byRootPage, byName: byName, owner: owner),
                  isDerived(objectName) else {
                return .corrupt(messages: problems)
            }
            if !damaged.contains(objectName) { damaged.append(objectName) }
        }
        return .derivedOnly(objects: damaged)
    }

    static func isOrphanPageMessage(_ message: String) -> Bool {
        guard message.hasPrefix("Page "), message.hasSuffix(": never used") else { return false }
        let number = message.dropFirst(5).dropLast(": never used".count)
        return !number.isEmpty && number.allSatisfy(\.isNumber)
    }

    private static func attributedObject(
        in message: String,
        byRootPage: [Int: SchemaObject],
        byName: [String: SchemaObject],
        owner: (SchemaObject) -> String
    ) -> String? {
        if message.hasPrefix("Tree "),
           let page = Int(message.dropFirst(5).prefix { $0.isNumber }),
           let object = byRootPage[page] {
            return owner(object)
        }
        for marker in [" in index ", " from index "] {
            if let range = message.range(of: marker) {
                let name = String(message[range.upperBound...].prefix { !$0.isWhitespace })
                return byName[name].map(owner)
            }
        }
        for marker in ["NULL value in ", "CHECK constraint failed in ", "NUMERIC value in ", "TEXT value in "] {
            if let range = message.range(of: marker) {
                let name = String(message[range.upperBound...].prefix { $0 != "." && !$0.isWhitespace })
                return byName[name].map(owner)
            }
        }
        return nil
    }

    // MARK: - Running the check

    /// Runs `check(_:maxErrors:isDerived:)` against an unopened SQLite file on disk (S10).
    static func check(at url: URL, maxErrors: Int = 100, isDerived: (String) -> Bool) -> Verdict {
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(handle) }
        guard rc == SQLITE_OK, let handle else {
            return .corrupt(messages: ["cannot open database at \(url.lastPathComponent) (rc=\(rc))"])
        }
        return check(handle, maxErrors: maxErrors, isDerived: isDerived)
    }

    /// Returns true only when the candidate backup file can be opened, contains the primary
    /// `ClipboardHistory` table, and has intact primary tables.
    static func isValidBackup(at url: URL, isDerived: (String) -> Bool) -> Bool {
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(handle) }
        guard rc == SQLITE_OK, let handle else { return false }
        guard (try? strings(handle, "SELECT 1 FROM sqlite_schema WHERE type = 'table' AND name = 'ClipboardHistory'")) == ["1"] else {
            return false
        }
        switch check(handle, isDerived: isDerived) {
        case .ok, .derivedOnly:
            return true
        case .corrupt, .unavailable:
            return false
        }
    }

    static func check(_ db: OpaquePointer, maxErrors: Int = 100, isDerived: (String) -> Bool) -> Verdict {
        let messages: [String]
        do {
            messages = try strings(db, "PRAGMA quick_check(\(max(1, maxErrors)))")
        } catch let error as SQLiteError {
            guard error.isCorruption else { return .unavailable(reason: error.message) }
            // The check aborts on an unreadable page, so nothing is attributed yet.
            return locateDamagedTables(db, fallback: [error.message], isDerived: isDerived)
        } catch {
            return .unavailable(reason: "\(error)")
        }
        if messages == ["ok"] { return .ok }
        guard let schema = try? schemaObjects(db) else { return .corrupt(messages: messages) }
        let verdict = classify(messages: messages, schema: schema, isDerived: isDerived)
        if case .corrupt = verdict {
            return locateDamagedTables(db, fallback: messages, isDerived: isDerived)
        }
        return verdict
    }

    /// Checks each table (with its indexes) on its own. Damage is "derived only"
    /// when every table that fails is derived and every primary table passes.
    private static func locateDamagedTables(
        _ db: OpaquePointer,
        fallback: [String],
        isDerived: (String) -> Bool
    ) -> Verdict {
        guard let schema = try? schemaObjects(db) else { return .corrupt(messages: fallback) }
        var damaged: [String] = []
        for table in schema where table.type == "table" && table.rootPage > 0 {
            do {
                if try strings(db, "PRAGMA quick_check(\(quoted(table.name)))") == ["ok"] { continue }
            } catch let error as SQLiteError where !error.isCorruption {
                return .unavailable(reason: error.message)
            } catch {}
            guard isDerived(table.name) else { return .corrupt(messages: fallback) }
            damaged.append(table.name)
        }
        return damaged.isEmpty ? .corrupt(messages: fallback) : .derivedOnly(objects: damaged)
    }

    static func schemaObjects(_ db: OpaquePointer) throws -> [SchemaObject] {
        var result: [SchemaObject] = []
        try forEachRow(db, "SELECT type, name, tbl_name, rootpage, sql FROM sqlite_schema") { statement in
            result.append(SchemaObject(
                type: text(statement, 0) ?? "",
                name: text(statement, 1) ?? "",
                table: text(statement, 2) ?? "",
                rootPage: Int(sqlite3_column_int64(statement, 3)),
                sql: text(statement, 4)
            ))
        }
        return result
    }

    // MARK: - Removing derived objects

    /// Drops every schema object for which `isDerived` holds, plus triggers whose
    /// body references one of them. Works even when the objects are unreadable
    /// or their virtual-table module is not registered on this connection.
    /// Returns the names that were removed.
    @discardableResult
    static func dropDerivedObjects(_ db: OpaquePointer, isDerived: (String) -> Bool) throws -> [String] {
        let schema = try schemaObjects(db)
        let derived = schema.filter { isDerived($0.name) || isDerived($0.table) }
        guard !derived.isEmpty else { return [] }
        let derivedTables = Set(derived.filter { $0.type == "table" }.map(\.name))
        let triggers = schema.filter { object in
            object.type == "trigger" && (derivedTables.contains(object.table)
                || derivedTables.contains { object.sql?.contains($0) == true })
        }

        for trigger in triggers {
            try exec(db, "DROP TRIGGER IF EXISTS \(quoted(trigger.name))")
        }
        for table in derived where table.type == "table" && table.sql?.uppercased().hasPrefix("CREATE VIRTUAL TABLE") == true {
            try? exec(db, "DROP TABLE IF EXISTS \(quoted(table.name))")
        }

        let remaining = try schemaObjects(db).filter { isDerived($0.name) || isDerived($0.table) }
        if !remaining.isEmpty {
            // Last resort documented by SQLite for unreadable objects: remove their
            // schema rows. The orphaned pages are reclaimed by the VACUUM below.
            let wasDefensive = deck_sqlite_set_defensive(db, 0)
            defer { if wasDefensive == 1 { _ = deck_sqlite_set_defensive(db, 1) } }
            try exec(db, "BEGIN IMMEDIATE")
            do {
                try exec(db, "PRAGMA writable_schema = ON")
                for object in remaining {
                    try exec(db, "DELETE FROM sqlite_schema WHERE name = \(literal(object.name))")
                }
                let version = try strings(db, "PRAGMA schema_version").first.flatMap { Int($0) } ?? 0
                try exec(db, "PRAGMA schema_version = \(version + 1)")
                try exec(db, "PRAGMA writable_schema = OFF")
                try exec(db, "COMMIT")
            } catch {
                try? exec(db, "PRAGMA writable_schema = OFF")
                try? exec(db, "ROLLBACK")
                throw error
            }
        }
        try exec(db, "VACUUM")
        return (triggers + derived).map(\.name)
    }

    // MARK: - Consistent snapshots

    /// Writes a transactionally consistent copy of the live database (including
    /// any WAL content) to `url` and verifies it before returning.
    static func writeVerifiedSnapshot(of db: OpaquePointer, to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        try exec(db, "VACUUM INTO \(literal(url.path))")
        var copy: OpaquePointer?
        guard sqlite3_open_v2(url.path, &copy, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let copy else {
            sqlite3_close(copy)
            throw SQLiteError(code: SQLITE_CANTOPEN, message: "cannot open snapshot at \(url.path)")
        }
        defer { sqlite3_close(copy) }
        let verdict = try strings(copy, "PRAGMA quick_check(1)")
        guard verdict == ["ok"] else {
            throw SQLiteError(code: SQLITE_CORRUPT, message: "snapshot failed quick_check: \(verdict.joined(separator: "; "))")
        }
    }

    // MARK: - Small C API helpers

    struct SQLiteError: Error, CustomStringConvertible {
        let code: Int32
        let message: String
        var isCorruption: Bool {
            let primary = code & 0xFF
            return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB
        }
        var description: String { "\(message) (code \(code))" }
    }

    static func exec(_ db: OpaquePointer, _ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &error)
        defer { sqlite3_free(error) }
        guard rc == SQLITE_OK else {
            throw SQLiteError(code: sqlite3_extended_errcode(db), message: error.map { String(cString: $0) } ?? "rc=\(rc)")
        }
    }

    static func strings(_ db: OpaquePointer, _ sql: String) throws -> [String] {
        var rows: [String] = []
        try forEachRow(db, sql) { rows.append(text($0, 0) ?? "") }
        return rows
    }

    private static func forEachRow(_ db: OpaquePointer, _ sql: String, _ body: (OpaquePointer) -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SQLiteError(code: sqlite3_extended_errcode(db), message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        while true {
            let rc = sqlite3_step(statement)
            if rc == SQLITE_ROW { body(statement); continue }
            if rc == SQLITE_DONE { return }
            throw SQLiteError(code: sqlite3_extended_errcode(db), message: String(cString: sqlite3_errmsg(db)))
        }
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }
    }

    static func quoted(_ identifier: String) -> String {
        "\"" + identifier.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func literal(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }
}
