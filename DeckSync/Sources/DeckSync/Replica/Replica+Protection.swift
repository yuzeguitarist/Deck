// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension Replica {
    /// Says in which way the documents of a file are stored.
    static let protectedKey = "protected"

    /// Stores the documents of a file in the other way, if they are not stored so already. Nobody may
    /// have the file open.
    public static func convert(_ path: String, isProtected: Bool, with protection: Protection) throws {
        let database = try Database(path: path)
        try createTables(database)
        let stored = try database.first("SELECT value FROM sync_state WHERE key = ?", protectedKey) { $0.int(0) } ?? 0
        guard (stored != 0) != isProtected else { return }

        try database.execute("PRAGMA secure_delete = ON")
        try database.transaction {
            var last = (kind: 0, id: "")
            while true {
                let rows = try database.query(
                    "SELECT kind, id, body FROM sync_documents WHERE (kind, id) > (?, ?) ORDER BY kind, id LIMIT 200", last.kind, last.id
                ) { (kind: $0.int(0), id: $0.string(1), body: $0.data(2)) }
                guard let end = rows.last else { break }
                for row in rows {
                    let body = isProtected ? try protection.seal(row.body) : try protection.open(row.body)
                    try database.run("UPDATE sync_documents SET body = ? WHERE kind = ? AND id = ?", body, row.kind, row.id)
                }
                last = (end.kind, end.id)
            }
            try database.run("INSERT OR REPLACE INTO sync_state(key, value) VALUES(?, ?)", protectedKey, isProtected)
        }
        // Pages that are no longer used still have the old text.
        try database.execute("VACUUM")
        try database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }
}
