// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Compression
import Foundation
import SQLite3
import UniformTypeIdentifiers

// SQLite C API macro is not imported into Swift; define it here.
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class PasteNowMigrationAdapter: ClipboardMigrationAdapter {
    var displayName: String { "PasteNow" }

    private struct PasteNowRow {
        let id: Int64
        let timestamp: Double?
        let updatedAt: Double?
        let text: String?
        let title: String?
        let baseType: String?
        let secondaryType: String?
        let appBundleId: String?
        let fileURLData: Data?
        let urlData: Data?
        let rtfData: Data?
        let thumbnailData: Data?
        let itemData: Data?
        let itemCompressed: Bool
        let appName: String?
        let appPath: String?
    }

    private struct AppInfo {
        let path: String
        let name: String
    }

    private struct ResolvedContent {
        let pasteboardType: NSPasteboard.PasteboardType
        let data: Data
        let previewData: Data?
        let searchText: String
        let contentLength: Int
    }

    func storageURL() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates: [URL] = [
            home.appending(path: "Library/Group Containers/KAQ3M6FSM7.app.pastenow.PasteNow/Documents/PasteNow.sqlite")
        ]

        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            return url
        }

        return nil
    }

    func scanItemCount() async throws -> Int {
        guard let url = storageURL() else {
            throw MigrationError.sourceNotFound
        }

        let db = try openDatabase(path: url.path)
        defer { sqlite3_close(db) }

        guard tableExists(in: db, name: "ZPASTEITEM") else {
            throw MigrationError.schemaUnsupported
        }

        return try fetchCount(in: db, table: "ZPASTEITEM", whereClause: " WHERE ZREMOVEDFROMALL IS NULL OR ZREMOVEDFROMALL = 0")
    }

    func importItems(progress: @escaping (ClipboardMigrationProgress) -> Void) async throws -> Int {
        guard let url = storageURL() else {
            throw MigrationError.sourceNotFound
        }

        let db = try openDatabase(path: url.path)
        defer { sqlite3_close(db) }

        guard tableExists(in: db, name: "ZPASTEITEM") else {
            throw MigrationError.schemaUnsupported
        }

        let total = try fetchCount(in: db, table: "ZPASTEITEM", whereClause: " WHERE ZREMOVEDFROMALL IS NULL OR ZREMOVEDFROMALL = 0")
        let query = """
        SELECT i.Z_PK, i.ZTIMESTAMP, i.ZUPDATEDATE, i.ZTEXT, i.ZTITLE,
               i.ZBASEUNIFORMTYPE, i.ZSECONDARYUNIFORMTYPE, i.ZAPPBUNDLEID,
               i.ZFILEURLDATA, i.ZURLDATA, i.ZRTFDATA, i.ZTHUMBNAILIMAGE,
               d.ZDATA, d.ZCOMPRESSED, a.ZBUNDLEID, a.ZNAME, a.ZPATH
        FROM ZPASTEITEM i
        LEFT JOIN ZPASTEITEMDATA d ON d.Z_PK = i.ZITEMDATA
        LEFT JOIN ZAPPLICATION a ON a.Z_PK = i.ZAPP
        WHERE i.ZREMOVEDFROMALL IS NULL OR i.ZREMOVEDFROMALL = 0
        ORDER BY i.Z_PK DESC
        """

        let statement = try prepareStatement(db, sql: query)
        defer { sqlite3_finalize(statement) }

        let externalDataDir = resolveExternalDataDir(dbURL: url)
        var imported = 0
        var lastProgressUpdate = 0
        var appCache: [String: AppInfo] = [:]
        var pendingItems: [ClipboardItem] = []
        let batchSize = 75
        let now = Int64(Date().timeIntervalSince1970)

        while sqlite3_step(statement) == SQLITE_ROW {
            if Task.isCancelled { break }

            let row = parseRow(statement: statement)
            let timestamp = resolveTimestamp(created: row.timestamp, updated: row.updatedAt, fallback: now)

            if let item = await buildClipboardItem(from: row, timestamp: timestamp, externalDataDir: externalDataDir, appCache: &appCache) {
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

private extension PasteNowMigrationAdapter {
    private func buildClipboardItem(
        from row: PasteNowRow,
        timestamp: Int64,
        externalDataDir: URL?,
        appCache: inout [String: AppInfo]
    ) async -> ClipboardItem? {
        guard let resolved = resolveContent(from: row, externalDataDir: externalDataDir) else { return nil }

        let appInfo = await resolveAppInfo(
            bundleIdentifier: row.appBundleId,
            appName: row.appName,
            appPath: row.appPath,
            cache: &appCache
        )

        return ClipboardItem(
            pasteboardType: resolved.pasteboardType,
            data: resolved.data,
            previewData: resolved.previewData,
            timestamp: timestamp,
            appPath: appInfo.path,
            appName: appInfo.name,
            searchText: resolved.searchText,
            contentLength: resolved.contentLength,
            tagId: -1,
            isTemporary: false
        )
    }

    private func resolveContent(from row: PasteNowRow, externalDataDir: URL?) -> ResolvedContent? {
        let baseType = row.baseType?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedText = normalizedPlainText(row.text)
        let normalizedTitle = normalizedPlainText(row.title)

        if isFileType(baseType) {
            let filePaths = resolveFilePaths(text: row.text, fileURLData: row.fileURLData)
            if !filePaths.isEmpty, let data = filePaths.joined(separator: "\n").data(using: .utf8) {
                return ResolvedContent(
                    pasteboardType: .fileURL,
                    data: data,
                    previewData: nil,
                    searchText: ClipboardItem.searchTextForFilePaths(filePaths),
                    contentLength: data.count
                )
            }
        }

        if isImageType(baseType) {
            if let resolved = resolveImageData(
                baseType: baseType,
                itemData: row.itemData,
                itemCompressed: row.itemCompressed,
                thumbnailData: row.thumbnailData,
                externalDataDir: externalDataDir
            ) {
                let preview = ClipboardItem.generatePreviewThumbnailData(from: resolved.data, maxSize: 200)
                return ResolvedContent(
                    pasteboardType: resolved.type,
                    data: resolved.data,
                    previewData: preview,
                    searchText: "",
                    contentLength: resolved.data.count
                )
            }
        }

        if isURLType(baseType) {
            if let urlString = resolveURLString(text: row.text, urlData: row.urlData, title: row.title),
               let data = urlString.data(using: .utf8) {
                let previewData = NSAttributedString(string: urlString).toData(with: .string)
                return ResolvedContent(
                    pasteboardType: .string,
                    data: data,
                    previewData: previewData,
                    searchText: urlString,
                    contentLength: urlString.count
                )
            }
        }

        if let rtfData = row.rtfData,
           let attributed = NSAttributedString(with: rtfData, type: .rtf) {
            let text = attributed.string
            if !normalizedPlainText(text).isEmpty {
                let preview = previewData(from: attributed, type: .rtf)
                return ResolvedContent(
                    pasteboardType: .rtf,
                    data: rtfData,
                    previewData: preview,
                    searchText: text,
                    contentLength: attributed.length
                )
            }
        }

        if !normalizedText.isEmpty, let data = row.text?.data(using: .utf8) {
            let preview = NSAttributedString(string: row.text ?? "").toData(with: .string)
            return ResolvedContent(
                pasteboardType: .string,
                data: data,
                previewData: preview,
                searchText: row.text ?? "",
                contentLength: row.text?.count ?? 0
            )
        }

        if !normalizedTitle.isEmpty, let data = row.title?.data(using: .utf8) {
            let preview = NSAttributedString(string: row.title ?? "").toData(with: .string)
            return ResolvedContent(
                pasteboardType: .string,
                data: data,
                previewData: preview,
                searchText: row.title ?? "",
                contentLength: row.title?.count ?? 0
            )
        }

        if let urlString = resolveURLString(text: nil, urlData: row.urlData, title: nil),
           let data = urlString.data(using: .utf8) {
            let previewData = NSAttributedString(string: urlString).toData(with: .string)
            return ResolvedContent(
                pasteboardType: .string,
                data: data,
                previewData: previewData,
                searchText: urlString,
                contentLength: urlString.count
            )
        }

        return nil
    }

    private func resolveAppInfo(
        bundleIdentifier: String?,
        appName: String?,
        appPath: String?,
        cache: inout [String: AppInfo]
    ) async -> AppInfo {
        let nameFallback = appName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pathFallback = appPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if let bundleIdentifier, !bundleIdentifier.isEmpty {
            if let cached = cache[bundleIdentifier] {
                return cached
            }

            let resolved = await MainActor.run { () -> AppInfo in
                if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
                    let path = appURL.path
                    let name = Bundle(url: appURL)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                        ?? Bundle(url: appURL)?.object(forInfoDictionaryKey: "CFBundleName") as? String
                        ?? appURL.deletingPathExtension().lastPathComponent
                    let finalName = name.isEmpty ? nameFallback : name
                    return AppInfo(path: path, name: finalName)
                }

                let fallbackName = nameFallback.isEmpty ? bundleIdentifier : nameFallback
                return AppInfo(path: pathFallback, name: fallbackName)
            }

            cache[bundleIdentifier] = resolved
            return resolved
        }

        if !pathFallback.isEmpty {
            let name = nameFallback.isEmpty
                ? URL(fileURLWithPath: pathFallback).deletingPathExtension().lastPathComponent
                : nameFallback
            return AppInfo(path: pathFallback, name: name)
        }

        return AppInfo(path: "", name: nameFallback)
    }

    private func resolveFilePaths(text: String?, fileURLData: Data?) -> [String] {
        let paths = resolveFilePaths(from: text)
        if !paths.isEmpty { return paths }

        guard let fileURLData, !fileURLData.isEmpty else { return [] }

        if let url = URL(dataRepresentation: fileURLData, relativeTo: nil, isAbsolute: true) {
            return [url.path]
        }

        var isStale = false
        if let url = try? URL(
            resolvingBookmarkData: fileURLData,
            options: [.withoutUI, .withoutMounting],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            return [url.path]
        }

        return []
    }

    private func resolveFilePaths(from raw: String?) -> [String] {
        guard let raw else { return [] }
        let components = raw
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var paths: [String] = []
        for component in components {
            if let url = URL(string: component), url.isFileURL {
                paths.append(url.path)
            } else {
                paths.append(component)
            }
        }

        if paths.isEmpty, let url = URL(string: raw), url.isFileURL {
            paths.append(url.path)
        }

        var unique: [String] = []
        var seen = Set<String>()
        for path in paths where seen.insert(path).inserted {
            unique.append(path)
        }
        return unique
    }

    private func resolveURLString(text: String?, urlData: Data?, title: String?) -> String? {
        if let urlData,
           let urlString = String(data: urlData, encoding: .utf8),
           !normalizedPlainText(urlString).isEmpty {
            return urlString
        }
        if let text, !normalizedPlainText(text).isEmpty {
            return text
        }
        if let title, !normalizedPlainText(title).isEmpty {
            return title
        }
        return nil
    }

    private func resolveImageData(
        baseType: String?,
        itemData: Data?,
        itemCompressed: Bool,
        thumbnailData: Data?,
        externalDataDir: URL?
    ) -> (data: Data, type: NSPasteboard.PasteboardType)? {
        if let itemData {
            if let resolved = resolveBinaryData(from: itemData, compressed: itemCompressed, externalDataDir: externalDataDir),
               let extracted = extractImageData(from: resolved) {
                let type = imagePasteboardType(baseType: baseType, data: extracted)
                return (data: extracted, type: type)
            }
        }

        if let thumbnailData,
           let resolved = resolveBinaryData(from: thumbnailData, compressed: false, externalDataDir: externalDataDir),
           let extracted = extractImageData(from: resolved) {
            let type = imagePasteboardType(baseType: baseType, data: extracted)
            return (data: extracted, type: type)
        }

        return nil
    }

    private func extractImageData(from data: Data) -> Data? {
        if detectImageType(from: data) != nil { return data }
        guard data.starts(with: Data([0x62, 0x70, 0x6C, 0x69, 0x73, 0x74])) else {
            return nil
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
            return nil
        }
        return findImageData(in: plist, depth: 0)
    }

    private func findImageData(in object: Any, depth: Int) -> Data? {
        if depth > 4 { return nil }

        if let data = object as? Data, detectImageType(from: data) != nil {
            return data
        }
        if let array = object as? [Any] {
            for item in array {
                if let found = findImageData(in: item, depth: depth + 1) {
                    return found
                }
            }
        }
        if let dict = object as? [AnyHashable: Any] {
            for value in dict.values {
                if let found = findImageData(in: value, depth: depth + 1) {
                    return found
                }
            }
        }
        return nil
    }

    private func resolveBinaryData(from data: Data, compressed: Bool, externalDataDir: URL?) -> Data? {
        if let externalName = externalBinaryName(from: data),
           let externalDataDir {
            let fileURL = externalDataDir.appendingPathComponent(externalName)
            if let externalData = try? Data(contentsOf: fileURL) {
                return decodeIfNeeded(externalData, compressed: true)
            }
        }
        return decodeIfNeeded(data, compressed: compressed)
    }

    private func externalBinaryName(from data: Data) -> String? {
        guard let first = data.first, first == 0x01 || first == 0x02 else { return nil }
        if first == 0x01, data.count > 4, data[1] == 0x62, data[2] == 0x76, data[3] == 0x78 {
            return nil
        }
        let trimmed = data.dropFirst()
        let nameBytes = trimmed.prefix { $0 != 0 }
        guard let name = String(bytes: nameBytes, encoding: .utf8),
              !name.isEmpty,
              name.contains("-") else {
            return nil
        }
        return name
    }

    private func decodeIfNeeded(_ data: Data, compressed: Bool) -> Data? {
        let isCompressed = compressed || isLZFSECompressed(data)
        guard isCompressed else { return data }
        let trimmed = stripLeadingMarkerIfNeeded(data)
        return decompressLZFSE(trimmed) ?? data
    }

    private func stripLeadingMarkerIfNeeded(_ data: Data) -> Data {
        guard data.count > 4 else { return data }
        guard data.first == 0x01 else { return data }
        if data[1] == 0x62 && data[2] == 0x76 && data[3] == 0x78 {
            return Data(data.dropFirst())
        }
        return data
    }

    private func isLZFSECompressed(_ data: Data) -> Bool {
        guard data.count >= 3 else { return false }
        let bytes = [UInt8](data.prefix(4))
        if bytes[0] == 0x62 && bytes[1] == 0x76 && bytes[2] == 0x78 { return true }
        if bytes.count >= 4, bytes[0] == 0x01 && bytes[1] == 0x62 && bytes[2] == 0x76 && bytes[3] == 0x78 {
            return true
        }
        return false
    }

    private func decompressLZFSE(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let sourceSize = data.count
        var destinationSize = max(sourceSize * 4, 1024)
        let maxSize = 64 * 1024 * 1024

        while destinationSize <= maxSize {
            var output = Data(count: destinationSize)
            let decoded = output.withUnsafeMutableBytes { destBytes -> Int in
                guard let destBase = destBytes.baseAddress else { return 0 }
                return data.withUnsafeBytes { srcBytes -> Int in
                    guard let srcBase = srcBytes.baseAddress else { return 0 }
                    return compression_decode_buffer(
                        destBase.assumingMemoryBound(to: UInt8.self),
                        destinationSize,
                        srcBase.assumingMemoryBound(to: UInt8.self),
                        sourceSize,
                        nil,
                        COMPRESSION_LZFSE
                    )
                }
            }

            if decoded == 0 { return nil }
            if decoded < destinationSize {
                output.count = decoded
                return output
            }
            destinationSize *= 2
        }

        return nil
    }

    private func resolveExternalDataDir(dbURL: URL) -> URL? {
        let dir = dbURL.deletingLastPathComponent().appending(path: ".PasteNow_SUPPORT/_EXTERNAL_DATA")
        guard FileManager.default.fileExists(atPath: dir.path) else { return nil }
        return dir
    }

    private func imagePasteboardType(baseType: String?, data: Data) -> NSPasteboard.PasteboardType {
        if let baseType {
            let type = NSPasteboard.PasteboardType(rawValue: baseType)
            if type.isImage() && baseType != UTType.image.identifier {
                return type
            }
        }
        return detectImageType(from: data) ?? .png
    }

    private func isImageType(_ type: String?) -> Bool {
        guard let type, let utType = UTType(type) else { return false }
        return utType.conforms(to: .image)
    }

    private func isFileType(_ type: String?) -> Bool {
        guard let type, let utType = UTType(type) else { return false }
        return utType.conforms(to: .fileURL)
    }

    private func isURLType(_ type: String?) -> Bool {
        guard let type, let utType = UTType(type) else { return false }
        return utType.conforms(to: .url)
    }

    private func previewData(from attributed: NSAttributedString, type: NSPasteboard.PasteboardType) -> Data? {
        let previewAttr = attributed.length > 250
            ? attributed.attributedSubstring(from: NSRange(location: 0, length: 250))
            : attributed
        return previewAttr.toData(with: type)
    }

    private func normalizedPlainText(_ text: String?) -> String {
        guard let text else { return "" }
        let stripped = text
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - SQLite Helpers

private extension PasteNowMigrationAdapter {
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

// MARK: - Row Parsing

private extension PasteNowMigrationAdapter {
    private func parseRow(statement: OpaquePointer) -> PasteNowRow {
        let id = sqlite3_column_int64(statement, 0)
        let timestamp = doubleValue(statement, index: 1)
        let updatedAt = doubleValue(statement, index: 2)
        let text = stringValue(statement, index: 3)
        let title = stringValue(statement, index: 4)
        let baseType = stringValue(statement, index: 5)
        let secondaryType = stringValue(statement, index: 6)
        let itemBundleId = stringValue(statement, index: 7)
        let fileURLData = dataValue(statement, index: 8)
        let urlData = dataValue(statement, index: 9)
        let rtfData = dataValue(statement, index: 10)
        let thumbnailData = dataValue(statement, index: 11)
        let itemData = dataValue(statement, index: 12)
        let itemCompressed = boolValue(statement, index: 13) == true
        let appBundleId = itemBundleId ?? stringValue(statement, index: 14)
        let appName = stringValue(statement, index: 15)
        let appPath = stringValue(statement, index: 16)

        return PasteNowRow(
            id: id,
            timestamp: timestamp,
            updatedAt: updatedAt,
            text: text,
            title: title,
            baseType: baseType,
            secondaryType: secondaryType,
            appBundleId: appBundleId,
            fileURLData: fileURLData,
            urlData: urlData,
            rtfData: rtfData,
            thumbnailData: thumbnailData,
            itemData: itemData,
            itemCompressed: itemCompressed,
            appName: appName,
            appPath: appPath
        )
    }

    private func stringValue(_ statement: OpaquePointer, index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let text = sqlite3_column_text(statement, index) else {
            return nil
        }
        return String(cString: text)
    }

    private func dataValue(_ statement: OpaquePointer, index: Int32) -> Data? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let blob = sqlite3_column_blob(statement, index) else {
            return nil
        }
        let length = Int(sqlite3_column_bytes(statement, index))
        return length > 0 ? Data(bytes: blob, count: length) : nil
    }

    private func doubleValue(_ statement: OpaquePointer, index: Int32) -> Double? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(statement, index)
    }

    private func boolValue(_ statement: OpaquePointer, index: Int32) -> Bool? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_int(statement, index) != 0
    }
}

// MARK: - Timestamp + Helpers

private extension PasteNowMigrationAdapter {
    private func resolveTimestamp(created: Double?, updated: Double?, fallback: Int64) -> Int64 {
        let createdValue = created ?? 0
        let value = createdValue > 0 ? createdValue : (updated ?? 0)
        guard value > 0 else { return fallback }
        if value > 1_000_000_000_000 {
            return Int64(value / 1000)
        }
        if value > 1_000_000_000 {
            return Int64(value)
        }
        return Int64(Date(timeIntervalSinceReferenceDate: value).timeIntervalSince1970)
    }

    private func detectImageType(from data: Data) -> NSPasteboard.PasteboardType? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return .jpeg
        }
        if bytes.count >= 8,
           bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 {
            return .png
        }
        if bytes.count >= 6,
           bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46 {
            return .gif
        }
        if bytes.count >= 4,
           (bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00)
            || (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A) {
            return .tiff
        }
        if bytes.count >= 2, bytes[0] == 0x42, bytes[1] == 0x4D {
            return .bmp
        }
        if data.count >= 12 {
            let signature = String(data: data.subdata(in: 4..<12), encoding: .ascii) ?? ""
            if signature.contains("ftypheic") { return .heic }
            if signature.contains("ftypheif") { return .heif }
        }
        return nil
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
