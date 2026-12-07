// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import SQLite3

// SQLite C API macro is not imported into Swift; define it here.
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

// MARK: - SQLite Helpers

extension PasteMigrationAdapter {
    /// Opens a SQLite database at `path` and returns the raw handle.
    /// Throws a `MigrationError.openFailed` with the SQLite error message when opening fails.
    func openDatabase(path: String) throws -> OpaquePointer {
        var db: OpaquePointer?
        if sqlite3_open(path, &db) == SQLITE_OK, let db {
            return db
        }
        let message: String
        if let db {
            message = String(cString: sqlite3_errmsg(db))
            sqlite3_close(db)
        } else {
            message = "Failed to open database at \(path)"
        }
        throw MigrationError.openFailed(message)
    }

    func tableExists(in db: OpaquePointer, name: String) -> Bool {
        let query = "SELECT name FROM sqlite_master WHERE type='table' AND name=?"
        guard let statement = try? prepareStatement(db, sql: query) else { return false }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, name, -1, SQLITE_TRANSIENT)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    func fetchColumns(in db: OpaquePointer, table: String) throws -> [String] {
        let statement = try prepareStatement(db, sql: "PRAGMA table_info(\(table))")
        defer { sqlite3_finalize(statement) }
        var columns: [String] = []

        while sqlite3_step(statement) == SQLITE_ROW {
            guard let text = sqlite3_column_text(statement, 1) else { continue }
            columns.append(String(cString: text))
        }

        return columns
    }

    func fetchCount(in db: OpaquePointer, table: String) throws -> Int {
        let statement = try prepareStatement(db, sql: "SELECT COUNT(*) FROM \(table)")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw MigrationError.queryFailed("count failed")
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    /// Prepares a SQLite statement and throws `queryFailed` on errors.
    func prepareStatement(_ db: OpaquePointer, sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement {
            return statement
        }
        throw MigrationError.queryFailed(sql)
    }

    func parseRow(statement: OpaquePointer, externalDataDirectory: URL) -> SnippetRow {
        let id = sqlite3_column_int64(statement, 0)
        let createdAt = sqlite3_column_double(statement, 1)
        let timestamp = sqlite3_column_double(statement, 2)
        let title = stringValue(statement, index: 3)
        let textLength = intValue(statement, index: 4)
        let numberOfFiles = intValue(statement, index: 5)
        let path = stringValue(statement, index: 6)
        let urlData = coreDataBlob(dataValue(statement, index: 7), externalDataDirectory: externalDataDirectory)
        let imageData = coreDataBlob(dataValue(statement, index: 8), externalDataDirectory: externalDataDirectory)
        let previewData = coreDataBlob(dataValue(statement, index: 9), externalDataDirectory: externalDataDirectory)
        let pasteboardItems = coreDataBlob(dataValue(statement, index: 10), externalDataDirectory: externalDataDirectory)
        let sourceBundleId = stringValue(statement, index: 11)
        let sourceAppName = stringValue(statement, index: 12)

        return SnippetRow(
            id: id,
            createdAt: createdAt,
            timestamp: timestamp,
            title: title,
            textLength: textLength,
            numberOfFiles: numberOfFiles,
            path: path,
            urlData: urlData,
            imageData: imageData,
            previewData: previewData,
            pasteboardItems: pasteboardItems,
            sourceBundleId: sourceBundleId,
            sourceAppName: sourceAppName
        )
    }

    private func stringValue(_ statement: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let text = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: text)
    }

    func decodedStringValue(_ statement: OpaquePointer, index: Int32) -> String? {
        if let text = stringValue(statement, index: index) {
            return text
        }
        if let data = dataValue(statement, index: index),
           let text = String(data: data, encoding: .utf8) {
            return text
        }

        let type = sqlite3_column_type(statement, index)
        if type == SQLITE_INTEGER {
            return String(sqlite3_column_int64(statement, index))
        }
        if type == SQLITE_FLOAT {
            return String(sqlite3_column_double(statement, index))
        }
        return nil
    }

    private func intValue(_ statement: OpaquePointer, index: Int32) -> Int? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(statement, index))
    }

    private func int64Value(_ statement: OpaquePointer, index: Int32) -> Int64? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_int64(statement, index)
    }

    func doubleValue(_ statement: OpaquePointer, index: Int32) -> Double? {
        let type = sqlite3_column_type(statement, index)
        switch type {
        case SQLITE_FLOAT:
            return sqlite3_column_double(statement, index)
        case SQLITE_INTEGER:
            return Double(sqlite3_column_int64(statement, index))
        case SQLITE_TEXT:
            if let text = stringValue(statement, index: index) {
                return Double(text)
            }
            return nil
        case SQLITE_BLOB:
            if let data = dataValue(statement, index: index),
               let text = String(data: data, encoding: .utf8) {
                return Double(text)
            }
            return nil
        default:
            return nil
        }
    }

    /// Core Data "Allows External Storage" binary field: first byte 0x01 means the data follows inline,
    /// 0x02 means a UUID follows, with the real data at `.<Store>_SUPPORT/_EXTERNAL_DATA/<UUID>`.
    /// Longer text/rich text is stored externally; not reading it previously imported only titles (#192).
    static func coreDataExternalDataDirectory(for storeURL: URL) -> URL {
        let storeName = storeURL.deletingPathExtension().lastPathComponent
        return storeURL.deletingLastPathComponent()
            .appending(path: ".\(storeName)_SUPPORT/_EXTERNAL_DATA")
    }

    private func coreDataBlob(_ data: Data?, externalDataDirectory: URL) -> Data? {
        guard let data, let marker = data.first else { return data }
        switch marker {
        case 0x01:
            return Data(data.dropFirst())
        case 0x02:
            let reference = String(decoding: data.dropFirst(), as: UTF8.self)
                .trimmingCharacters(in: .controlCharacters.union(.whitespacesAndNewlines))
            guard !reference.isEmpty, !reference.contains("/") else { return nil }
            return try? Data(contentsOf: externalDataDirectory.appending(path: reference))
        default:
            return data
        }
    }

    private func dataValue(_ statement: OpaquePointer, index: Int32) -> Data? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
        guard let blob = sqlite3_column_blob(statement, index) else { return nil }
        let length = Int(sqlite3_column_bytes(statement, index))
        guard length > 0 else { return Data() }
        return Data(bytes: blob, count: length)
    }
}
