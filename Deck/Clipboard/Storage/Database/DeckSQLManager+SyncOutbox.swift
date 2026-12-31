// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite

// What iCloud sync keeps in the history database.
//
// - `SyncOutbox`: what happened to rows, written by triggers, so that no writer can be forgotten,
//   and when the person cleared the history.
// - `SyncControl`, one row: whether the running transaction keeps to this Mac (`applying`), and how
//   far the history has followed the replica. The place is stored with the rows, so a history that
//   is lost or restored from a backup goes on from where it was.
// - `SyncWaiting`: clips of other devices that cannot be shown yet.
// - `SyncOriginals`: which copy supplied a row's data. Copies can keep the same clip id.
//
// The triggers exist only while sync is on.
extension DeckSQLManager {
    nonisolated struct SyncPlace: Sendable, Equatable {
        /// The replica that `sequence` counts in.
        var replica = ""
        var sequence = 0
        /// Whether the replica has had all of the history once.
        var isComplete = false
    }

    nonisolated enum SyncError: Error {
        case databaseUnavailable
        /// The history is protected and its key cannot be read now.
        case locked
    }

    nonisolated func createSyncTables(in db: Connection) throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS SyncOutbox(
                unique_id TEXT NOT NULL, op TEXT NOT NULL, seq INTEGER PRIMARY KEY AUTOINCREMENT
            );
            CREATE TABLE IF NOT EXISTS SyncControl(
                applying INTEGER NOT NULL DEFAULT 0, replica TEXT NOT NULL DEFAULT '',
                sequence INTEGER NOT NULL DEFAULT 0, complete INTEGER NOT NULL DEFAULT 0
            );
            INSERT INTO SyncControl(applying) SELECT 0 WHERE NOT EXISTS (SELECT 1 FROM SyncControl);
            CREATE TABLE IF NOT EXISTS SyncWaiting(unique_id TEXT PRIMARY KEY) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS SyncOriginals(history_id INTEGER PRIMARY KEY, version TEXT NOT NULL);
            """)
        if syncRecorder != nil { try installSyncTriggers(in: db) }
    }

    // MARK: Recording

    /// Starts to record changes of the history. `recorder` is called on the writer queue, before
    /// the transaction ends.
    nonisolated func startSyncRecording(_ recorder: @escaping @Sendable () -> Void) {
        syncOnDBQueue {
            syncRecorder = recorder
            guard let db else { return }
            do {
                try installSyncTriggers(in: db)
            } catch {
                log.error("Failed to install the sync triggers: \(error.localizedDescription)")
            }
        }
    }

    /// Ends recording and forgets everything that sync kept here.
    nonisolated func stopSyncRecording() {
        syncOnDBQueue {
            syncRecorder = nil
            guard let db else { return }
            db.updateHook(nil)
            do {
                guard try db.scalar("SELECT COUNT(*) FROM sqlite_master WHERE name = 'SyncOutbox_insert'") as? Int64 != 0 else { return }
                try db.transaction(.immediate) {
                    try dropSyncTriggers(in: db)
                    try db.execute("""
                        DELETE FROM SyncOutbox;
                        DELETE FROM SyncWaiting;
                        DELETE FROM SyncOriginals;
                        UPDATE SyncControl SET replica = '', sequence = 0, complete = 0;
                        """)
                }
            } catch {
                log.error("Failed to remove the sync triggers: \(error.localizedDescription)")
            }
        }
    }

    private nonisolated static let syncTriggers: [(name: String, event: String, condition: String, operation: SyncOperation)] = {
        func staysHere(_ row: String) -> String { "(\(row).is_temporary <> 0 OR \(row).tag_id = \(HistoryRecord.sensitiveTagId))" }
        let sameEncryption = "NEW.is_encrypted = OLD.is_encrypted"
        return [
            ("SyncOutbox_insert", "INSERT", "NEW.unique_id <> ''", .copy),
            // Of all updates only the upsert of a clip that is copied again sets the app.
            ("SyncOutbox_copy", "UPDATE OF app_path, unique_id", "NEW.unique_id <> ''", .copy),
            // Replacing a row's content changes its unique_id; the previous clip is gone from this Mac.
            ("SyncOutbox_replace", "UPDATE OF unique_id",
             "OLD.unique_id <> '' AND OLD.unique_id <> NEW.unique_id AND NOT \(staysHere("OLD"))", .delete),
            ("SyncOutbox_use", "UPDATE OF timestamp", "NEW.timestamp <> OLD.timestamp", .use),
            ("SyncOutbox_title", "UPDATE OF custom_title", "NEW.custom_title IS NOT OLD.custom_title AND \(sameEncryption)", .title),
            ("SyncOutbox_tag", "UPDATE OF tag_id", "NEW.tag_id <> OLD.tag_id", .tag),
            ("SyncOutbox_text", "UPDATE OF search_text",
             "NEW.item_type = 'image' AND NEW.search_text IS NOT OLD.search_text AND \(sameEncryption)", .text),
            ("SyncOutbox_share", "UPDATE OF is_temporary, tag_id", "\(staysHere("NEW")) <> \(staysHere("OLD"))", .share),
            ("SyncOutbox_delete", "DELETE", "OLD.unique_id <> '' AND NOT \(staysHere("OLD"))", .delete)
        ]
    }()

    nonisolated func installSyncTriggers(in db: Connection) throws {
        try db.transaction(.immediate) {
            try dropSyncTriggers(in: db)
            try db.execute("""
                CREATE TRIGGER SyncOriginals_delete AFTER DELETE ON ClipboardHistory
                BEGIN DELETE FROM SyncOriginals WHERE history_id = OLD.id; END
                """)
            for trigger in Self.syncTriggers {
                let row = trigger.operation == .delete ? "OLD" : "NEW"
                try db.execute("""
                    CREATE TRIGGER \(trigger.name) AFTER \(trigger.event) ON ClipboardHistory
                    WHEN \(trigger.condition) AND (SELECT applying FROM SyncControl) = 0
                    BEGIN
                        INSERT INTO SyncOutbox(unique_id, op) VALUES (\(row).unique_id, '\(trigger.operation.rawValue)');
                    END
                    """)
            }
        }
        let recorder = syncRecorder
        db.updateHook { operation, _, table, _ in
            if operation == .insert, table == "SyncOutbox" { recorder?() }
        }
    }

    private nonisolated func dropSyncTriggers(in db: Connection) throws {
        try db.execute("DROP TRIGGER IF EXISTS SyncOriginals_delete")
        for trigger in Self.syncTriggers { try db.execute("DROP TRIGGER IF EXISTS \(trigger.name)") }
    }

    /// Records when the person cleared the history with `clear`, so that other devices also lose the
    /// clips that this Mac no longer had. Only while the triggers record, and inside an immediate
    /// transaction: every row that the outbox gets after the clearing is then a delete of `clear`.
    static nonisolated func recordClearing(_ db: Connection, around clear: () throws -> Void) throws {
        let time = String(UInt64(Date().timeIntervalSince1970 * 1000))
        // A `SyncClearing`: the time, and the place of the history in its replica.
        try db.run("""
            INSERT INTO SyncOutbox(unique_id, op) SELECT ? || ' ' || sequence || ' ' || replica, ? FROM SyncControl
            WHERE EXISTS (SELECT 1 FROM sqlite_master WHERE type = 'trigger' AND name = 'SyncOutbox_delete')
                AND applying = 0
            """, time, SyncOperation.clear.rawValue)
        guard db.changes > 0 else { return try clear() }
        let clearing = db.lastInsertRowid
        try clear()
        // The clearing stands for these deletes: one of them would also delete a clip that another
        // device copied again after the clearing and that the replica has before the clearing is sent.
        try db.run("UPDATE SyncOutbox SET op = ? WHERE seq > ?", SyncOperation.cleared.rawValue, clearing)
    }

    /// Upkeep of this Mac, and what came from other devices: nothing that they have to hear of.
    /// Only inside a transaction.
    static nonisolated func keepingToThisMac<T>(_ db: Connection, _ body: () throws -> T) throws -> T {
        try db.run("UPDATE SyncControl SET applying = 1")
        let result = try body()
        try db.run("UPDATE SyncControl SET applying = 0")
        return result
    }

    // MARK: Outbox

    nonisolated func syncOutbox(limit: Int) async throws -> [SyncOutboxRow] {
        try await syncWork { db in
            try db.prepareRowIterator("SELECT seq, unique_id, op FROM SyncOutbox ORDER BY seq LIMIT \(limit)").compactMap { row in
                let operation = SyncOperation(rawValue: try row.get(Expression<String>("op")))
                guard let operation else { return nil }
                return SyncOutboxRow(
                    sequence: try row.get(Expression<Int64>("seq")), uniqueId: try row.get(Col.uniqueId), operation: operation)
            }
        }
    }

    nonisolated func removeSyncOutbox(through sequence: Int64) async throws {
        try await syncWork { db in _ = try db.run("DELETE FROM SyncOutbox WHERE seq <= ?", sequence) }
    }

    // MARK: Place

    nonisolated func syncPlace() async throws -> SyncPlace {
        try await syncWork { db in
            guard let row = try db.prepare("SELECT replica, sequence, complete FROM SyncControl").failableNext(),
                  let replica = row[0] as? String, let sequence = row[1] as? Int64, let complete = row[2] as? Int64 else { return SyncPlace() }
            return SyncPlace(replica: replica, sequence: Int(sequence), isComplete: complete != 0)
        }
    }

    /// Begins to follow a replica from its start, which ends at `end` now. A clearing that waits to
    /// be sent and names no replica or another one deletes what this one has up to there: with sync
    /// on, the person cleared the history of the other devices too, and this is what this Mac knows
    /// of theirs.
    nonisolated func beginSync(with replica: String, upTo end: Int) async throws {
        try await syncWork { db in
            try db.transaction(.immediate) {
                try db.run("UPDATE SyncControl SET replica = ?, sequence = 0, complete = 0", replica)
                try db.run("DELETE FROM SyncWaiting")
                let clearings = try db.prepareRowIterator("SELECT seq, unique_id FROM SyncOutbox WHERE op = ?", bindings: SyncOperation.clear.rawValue)
                    .map { (try $0.get(Expression<Int64>("seq")), try $0.get(Col.uniqueId)) }
                for (row, text) in clearings {
                    guard let clearing = SyncClearing(text), clearing.replica != replica else { continue }
                    let joined = SyncClearing(replica: replica, sequence: end, milliseconds: clearing.milliseconds)
                    try db.run("UPDATE SyncOutbox SET unique_id = ? WHERE seq = ?", joined.text, row)
                }
            }
        }
    }

    nonisolated func completeSync(with replica: String) async throws {
        try await syncWork { db in _ = try db.run("UPDATE SyncControl SET complete = 1 WHERE replica = ?", replica) }
    }

    nonisolated func syncWaiting() async throws -> [String] {
        try await syncWork { db in
            try db.prepareRowIterator("SELECT unique_id FROM SyncWaiting").map { try $0.get(Col.uniqueId) }
        }
    }

    /// Runs on the background lane of the writer, behind what the person is doing.
    nonisolated func syncWork<T: Sendable>(_ work: @escaping @Sendable (Connection) throws -> T) async throws -> T {
        let result = await withDBAsyncBackground { () throws -> T? in
            guard let db = self.db else { return nil }
            return try work(db)
        } ?? nil
        guard let result else { throw SyncError.databaseUnavailable }
        return result
    }
}
