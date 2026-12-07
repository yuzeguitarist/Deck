// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import SQLite3

// SQLite C API macro is not imported into Swift; define it here.
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class PasteBarMigrationAdapter: ClipboardMigrationAdapter {
    var displayName: String { "PasteBar" }

    private struct AppInfo {
        let path: String
        let name: String
    }

    func storageURL() -> URL? {
        resolveDatabaseURL()
    }

    func scanItemCount() async throws -> Int {
        guard let url = storageURL() else {
            throw MigrationError.sourceNotFound
        }

        let db = try openDatabase(path: url.path)
        defer { sqlite3_close(db) }

        guard tableExists(in: db, name: "clipboard_history") else {
            throw MigrationError.schemaUnsupported
        }

        return try fetchCount(in: db, table: "clipboard_history", whereClause: "")
    }

    func importItems(progress: @escaping (ClipboardMigrationProgress) -> Void) async throws -> Int {
        guard let url = storageURL() else {
            throw MigrationError.sourceNotFound
        }

        let db = try openDatabase(path: url.path)
        defer { sqlite3_close(db) }

        guard tableExists(in: db, name: "clipboard_history") else {
            throw MigrationError.schemaUnsupported
        }

        let columnSet = Set(try fetchColumns(in: db, table: "clipboard_history"))
        let selectColumns = buildSelectColumns(available: columnSet)
        guard !selectColumns.isEmpty else {
            throw MigrationError.schemaUnsupported
        }

        let total = try fetchCount(in: db, table: "clipboard_history", whereClause: "")
        let orderClause = columnSet.contains("created_at") ? " ORDER BY created_at DESC" : ""

        let query = "SELECT \(selectColumns.joined(separator: ", ")) FROM clipboard_history\(orderClause)"
        let statement = try prepareStatement(db, sql: query)
        defer { sqlite3_finalize(statement) }

        let columnIndex = indexColumns(selectColumns)
        var imported = 0
        var lastProgressUpdate = 0
        let dataDir = url.deletingLastPathComponent()
        let now = Int64(Date().timeIntervalSince1970)
        var appCache: [String: AppInfo] = [:]
        var pendingItems: [ClipboardItem] = []
        let batchSize = 75

        while sqlite3_step(statement) == SQLITE_ROW {
            if Task.isCancelled { break }

            let value = stringValue(statement, index: columnIndex["value"])
                ?? stringValue(statement, index: columnIndex["value_preview"])
                ?? stringValue(statement, index: columnIndex["title"])
            let imagePath = stringValue(statement, index: columnIndex["image_path_full_res"])
            let imageDataLowRes = dataValue(statement, index: columnIndex["image_data_low_res"])
            let isImage = boolValue(statement, index: columnIndex["is_image"]) == true
            let createdAt = int64Value(statement, index: columnIndex["created_at"]) ?? 0
            let copiedFromApp = stringValue(statement, index: columnIndex["copied_from_app"])

            let timestamp = resolveTimestamp(from: createdAt, fallback: now)
            let hasImagePayload = isImage || imagePath != nil || imageDataLowRes != nil

            if hasImagePayload, let item = await buildImageItem(
                imagePath: imagePath,
                imageDataLowRes: imageDataLowRes,
                timestamp: timestamp,
                dataDir: dataDir,
                copiedFromApp: copiedFromApp,
                appCache: &appCache
            ) {
                pendingItems.append(item)
            } else if let text = value,
                      let item = await buildTextItem(
                        text: text,
                        timestamp: timestamp,
                        copiedFromApp: copiedFromApp,
                        appCache: &appCache
                      ) {
                pendingItems.append(item)
            }

            if pendingItems.count >= batchSize {
                await flushBatch(
                    &pendingItems,
                    total: total,
                    imported: &imported,
                    progress: progress,
                    lastProgressUpdate: &lastProgressUpdate
                )
            }
        }

        if !pendingItems.isEmpty {
            await flushBatch(
                &pendingItems,
                total: total,
                imported: &imported,
                progress: progress,
                lastProgressUpdate: &lastProgressUpdate
            )
        }

        await DeckDataStore.shared.loadInitialData()
        return imported
    }
}

// MARK: - Data Mapping

private extension PasteBarMigrationAdapter {
    private func buildTextItem(
        text: String,
        timestamp: Int64,
        copiedFromApp: String?,
        appCache: inout [String: AppInfo]
    ) async -> ClipboardItem? {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, let data = text.data(using: .utf8) else { return nil }

        let attributed = NSAttributedString(string: text)
        let previewData = attributed.toData(with: .string)

        let appInfo = await resolveAppInfo(bundleIdentifier: copiedFromApp, cache: &appCache)
        let appName = appInfo.name.isEmpty ? (copiedFromApp ?? "") : appInfo.name

        return ClipboardItem(
            pasteboardType: .string,
            data: data,
            previewData: previewData,
            timestamp: timestamp,
            appPath: appInfo.path,
            appName: appName,
            searchText: text,
            contentLength: text.count,
            tagId: -1,
            isTemporary: false
        )
    }

    private func buildImageItem(
        imagePath: String?,
        imageDataLowRes: Data?,
        timestamp: Int64,
        dataDir: URL,
        copiedFromApp: String?,
        appCache: inout [String: AppInfo]
    ) async -> ClipboardItem? {
        var resolvedPath: String?
        if let imagePath {
            resolvedPath = resolveImagePath(imagePath, dataDir: dataDir)
        }

        var fullData: Data?
        if let resolvedPath, FileManager.default.fileExists(atPath: resolvedPath) {
            fullData = try? Data(contentsOf: URL(fileURLWithPath: resolvedPath))
        }

        let data = fullData ?? imageDataLowRes
        guard let data, !data.isEmpty else { return nil }

        let previewData: Data? = {
            if let fullData {
                return ClipboardItem.generatePreviewThumbnailData(from: fullData, maxSize: 200)
            }
            return imageDataLowRes
        }()

        let type = pasteboardType(forPath: resolvedPath)
        let appInfo = await resolveAppInfo(bundleIdentifier: copiedFromApp, cache: &appCache)
        let appName = appInfo.name.isEmpty ? (copiedFromApp ?? "") : appInfo.name

        return ClipboardItem(
            pasteboardType: type,
            data: data,
            previewData: previewData,
            timestamp: timestamp,
            appPath: appInfo.path,
            appName: appName,
            searchText: "",
            contentLength: data.count,
            tagId: -1,
            isTemporary: false
        )
    }

    private func resolveAppInfo(bundleIdentifier: String?, cache: inout [String: AppInfo]) async -> AppInfo {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else {
            return AppInfo(path: "", name: "")
        }

        if let cached = cache[bundleIdentifier] {
            return cached
        }

        let resolved = await MainActor.run { () -> AppInfo in
            guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
                return AppInfo(path: "", name: bundleIdentifier)
            }
            let path = appURL.path
            let name = Bundle(url: appURL)?.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? Bundle(url: appURL)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? appURL.deletingPathExtension().lastPathComponent
            return AppInfo(path: path, name: name)
        }

        cache[bundleIdentifier] = resolved
        return resolved
    }
}

// MARK: - SQLite Helpers

private extension PasteBarMigrationAdapter {
    private func openDatabase(path: String) throws -> OpaquePointer {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(path, &db, flags, nil) != SQLITE_OK {
            let message = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            throw MigrationError.openFailed(message)
        }
        guard let db else {
            throw MigrationError.openFailed("Failed to open database (nil handle)")
        }
        sqlite3_busy_timeout(db, 1500)
        return db
    }

    private func prepareStatement(_ db: OpaquePointer, sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &statement, nil) != SQLITE_OK {
            let message = String(cString: sqlite3_errmsg(db))
            throw MigrationError.queryFailed(message)
        }
        guard let statement else {
            throw MigrationError.queryFailed("Failed to prepare statement")
        }
        return statement
    }

    private func tableExists(in db: OpaquePointer, name: String) -> Bool {
        let sql = "SELECT name FROM sqlite_master WHERE type='table' AND name=?"
        guard let statement = try? prepareStatement(db, sql: sql) else { return false }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, name, -1, SQLITE_TRANSIENT)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    private func fetchColumns(in db: OpaquePointer, table: String) throws -> [String] {
        let statement = try prepareStatement(db, sql: "PRAGMA table_info(\(quote(table)))")
        defer { sqlite3_finalize(statement) }

        var columns: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let name = sqlite3_column_text(statement, 1) {
                columns.append(String(cString: name))
            }
        }
        return columns
    }

    private func fetchCount(in db: OpaquePointer, table: String, whereClause: String) throws -> Int {
        let statement = try prepareStatement(db, sql: "SELECT COUNT(*) FROM \(quote(table))\(whereClause)")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw MigrationError.queryFailed("count failed")
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    private func quote(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }
}

// MARK: - Parsing Helpers

private extension PasteBarMigrationAdapter {
    private func buildSelectColumns(available: Set<String>) -> [String] {
        let desired = [
            "title",
            "value",
            "value_preview",
            "is_image",
            "image_path_full_res",
            "image_data_low_res",
            "created_at",
            "copied_from_app"
        ]
        return desired.filter { available.contains($0) }
    }

    private func indexColumns(_ columns: [String]) -> [String: Int] {
        var index: [String: Int] = [:]
        for (offset, name) in columns.enumerated() {
            index[name] = offset
        }
        return index
    }

    private func stringValue(_ statement: OpaquePointer, index: Int?) -> String? {
        guard let index else { return nil }
        guard sqlite3_column_type(statement, Int32(index)) != SQLITE_NULL,
              let text = sqlite3_column_text(statement, Int32(index)) else {
            return nil
        }
        return String(cString: text)
    }

    private func boolValue(_ statement: OpaquePointer, index: Int?) -> Bool? {
        guard let index else { return nil }
        guard sqlite3_column_type(statement, Int32(index)) != SQLITE_NULL else { return nil }
        return sqlite3_column_int(statement, Int32(index)) != 0
    }

    private func int64Value(_ statement: OpaquePointer, index: Int?) -> Int64? {
        guard let index else { return nil }
        guard sqlite3_column_type(statement, Int32(index)) != SQLITE_NULL else { return nil }
        return sqlite3_column_int64(statement, Int32(index))
    }

    private func dataValue(_ statement: OpaquePointer, index: Int?) -> Data? {
        guard let index else { return nil }
        guard sqlite3_column_type(statement, Int32(index)) != SQLITE_NULL,
              let blob = sqlite3_column_blob(statement, Int32(index)) else {
            return nil
        }
        let length = Int(sqlite3_column_bytes(statement, Int32(index)))
        return length > 0 ? Data(bytes: blob, count: length) : nil
    }

    private func resolveTimestamp(from value: Int64, fallback: Int64) -> Int64 {
        if value <= 0 { return fallback }
        if value > 1_000_000_000_000 {
            return value / 1000
        }
        return value
    }

    private func resolveImagePath(_ rawPath: String, dataDir: URL) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }

        if trimmed.contains("{{base_folder}}") {
            return trimmed.replacingOccurrences(of: "{{base_folder}}", with: dataDir.path)
        }

        if trimmed.hasPrefix("~/") {
            return (trimmed as NSString).expandingTildeInPath
        }

        if trimmed.hasPrefix("/") {
            return trimmed
        }

        return dataDir.appending(path: trimmed).path
    }

    private func pasteboardType(forPath path: String?) -> NSPasteboard.PasteboardType {
        guard let path else { return .png }
        switch path.lowercased().split(separator: ".").last.map(String.init) {
        case "jpg", "jpeg":
            return .jpeg
        case "png":
            return .png
        case "gif":
            return .gif
        case "heic":
            return .heic
        case "heif":
            return .heif
        case "webp":
            return .webp
        case "bmp":
            return .bmp
        case "tif", "tiff":
            return .tiff
        default:
            return .png
        }
    }
}

// MARK: - Path Resolution

private extension PasteBarMigrationAdapter {
    private func resolveDatabaseURL() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let appSupport = home.appending(path: "Library/Application Support")
        let bases = [
            appSupport.appending(path: "PasteBar"),
            appSupport.appending(path: "app.anothervision.pasteBar")
        ]

        var candidates: [URL] = []
        var seen = Set<String>()

        for base in bases {
            if let customPath = customDataPath(from: base.appending(path: "pastebar_settings.yaml")) {
                candidates.append(customPath)
                candidates.append(customPath.appending(path: "pastebar-data"))
            }
            candidates.append(base)
            candidates.append(base.appending(path: "pastebar-data"))
        }

        for dir in candidates {
            let key = dir.path
            guard !seen.contains(key) else { continue }
            seen.insert(key)

            let prod = dir.appending(path: "pastebar-db.data")
            if FileManager.default.fileExists(atPath: prod.path) {
                return prod
            }

            let dev = dir.appending(path: "local.pastebar-db.data")
            if FileManager.default.fileExists(atPath: dev.path) {
                return dev
            }
        }

        return nil
    }

    private func customDataPath(from configURL: URL) -> URL? {
        guard FileManager.default.fileExists(atPath: configURL.path),
              let contents = try? String(contentsOf: configURL, encoding: .utf8) else {
            return nil
        }

        for line in contents.split(whereSeparator: \.isNewline) {
            let trimmed = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("custom_db_path:") else { continue }
            let valueStart = trimmed.index(trimmed.startIndex, offsetBy: "custom_db_path:".count)
            let rawValue = trimmed[valueStart...].trimmingCharacters(in: .whitespacesAndNewlines)
            let cleaned = stripYAMLQuotes(from: rawValue)
            if cleaned.isEmpty || cleaned == "null" {
                return nil
            }
            let expanded = (cleaned as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded)
        }

        return nil
    }

    private func stripYAMLQuotes(from value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\""), trimmed.hasSuffix("\""), trimmed.count >= 2 {
            return String(trimmed.dropFirst().dropLast())
        }
        if trimmed.hasPrefix("'"), trimmed.hasSuffix("'"), trimmed.count >= 2 {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private func flushBatch(
        _ items: inout [ClipboardItem],
        total: Int,
        imported: inout Int,
        progress: @escaping (ClipboardMigrationProgress) -> Void,
        lastProgressUpdate: inout Int
    ) async {
        guard !items.isEmpty else { return }
        let inserted = await insertBatchEnsuringDatabase(items)
        items.removeAll(keepingCapacity: true)

        if inserted > 0 {
            imported += inserted
            if imported - lastProgressUpdate >= 25 || imported >= total {
                progress(ClipboardMigrationProgress(imported: imported, total: total))
                lastProgressUpdate = imported
            }
        }

        await Task.yield()
    }
}
