// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Import clipboard history from UsePasteAgain / CliperX (Core Data SQLite + Payloads).

import AppKit
import Foundation
import SQLite3
import UniformTypeIdentifiers

/// Migrates from UsePasteAgain (`com.infinity.UsePasteAgain.mac`), internal store name CliperX.
final class CliperXMigrationAdapter: ClipboardMigrationAdapter {
    /// Plain fallback only; `WelcomeView` / `SettingsView` localize via `Migration.Source.CliperX`.
    var displayName: String { "CliperX" }

    /// When set (e.g. after NSOpenPanel), this database is used instead of the default container path.
    private let overrideDatabaseURL: URL?

    init(overrideDatabaseURL: URL? = nil) {
        self.overrideDatabaseURL = overrideDatabaseURL
    }

    func storageURL() -> URL? {
        if let overrideDatabaseURL {
            return overrideDatabaseURL
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates: [URL] = [
            home.appending(path: "Library/Containers/com.infinity.UsePasteAgain.mac/Data/Library/Application Support/CliperX/History.sqlite")
        ]
        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        return nil
    }

    /// Directory containing `Payloads` / `Previews` for the given database URL.
    private func supportDirectory(for databaseURL: URL) -> URL {
        databaseURL.deletingLastPathComponent()
    }

    func scanItemCount() async throws -> Int {
        guard let url = storageURL() else {
            throw MigrationError.sourceNotFound
        }
        let db = try openDatabase(path: url.path)
        defer { sqlite3_close(db) }
        return try fetchImportableCount(in: db)
    }

    func importItems(progress: @escaping (ClipboardMigrationProgress) -> Void) async throws -> Int {
        try await importItems(authenticationReason: nil, progress: progress)
    }

    func importItems(authenticationReason: String?, progress: @escaping (ClipboardMigrationProgress) -> Void) async throws -> Int {
        if DeckUserDefaults.securityModeEnabled {
            let reason = authenticationReason ?? NSLocalizedString(
                "验证身份以导入数据",
                comment: "Authenticate to import data"
            )
            let authenticated = await SecurityService.shared.authenticate(reason: reason)
            guard authenticated else {
                throw MigrationError.authenticationFailed
            }
        }

        guard let dbURL = storageURL() else {
            throw MigrationError.sourceNotFound
        }

        let supportDir = supportDirectory(for: dbURL)
        let db = try openDatabase(path: dbURL.path)
        defer { sqlite3_close(db) }

        let total = try fetchImportableCount(in: db)
        var imported = 0
        var lastProgressUpdate = 0
        var appCache: [String: CliperXAppInfo] = [:]
        var pending: [ClipboardItem] = []
        let batchSize = 75

        let sql = """
        SELECT Z_PK, ZCREATEDAT, ZTYPERAW, ZTEXTSUMMARY, ZPREVIEWPATH,
               ZSOURCEAPPNAME, ZSOURCEBUNDLEID, ZID, ZPAYLOADDATA
        FROM ZCLIPBOARDITEM
        WHERE ZDELETEDAT IS NULL AND ZTRASHEDAT IS NULL
        ORDER BY ZCREATEDAT ASC, Z_PK ASC
        """

        let statement = try prepareStatement(db, sql: sql)
        defer { sqlite3_finalize(statement) }

        while sqlite3_step(statement) == SQLITE_ROW {
            if Task.isCancelled { break }

            let row = parseRow(statement: statement)
            if let item = await buildClipboardItem(
                row: row,
                supportDir: supportDir,
                appCache: &appCache
            ) {
                pending.append(item)
            }

            if pending.count >= batchSize {
                await flushBatch(
                    &pending,
                    total: total,
                    imported: &imported,
                    progress: progress,
                    lastProgressUpdate: &lastProgressUpdate
                )
            }
        }

        if !pending.isEmpty {
            await flushBatch(
                &pending,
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

private struct CliperXRow {
    let pk: Int64
    let createdAtReference: Double
    let typeRaw: String
    let textSummary: String?
    let previewPath: String?
    let sourceAppName: String?
    let sourceBundleID: String?
    let idBlob: Data?
    let payloadBlob: Data?
}

private struct CliperXAppInfo {
    let path: String
    let name: String
}

private struct CliperXPayloadJSON: Decodable {
    var kind: String?
    var bind: String?
    var text: String?
    var url: String?
    var path: String?
    var files: [String]?
    var format: String?
    var plainText: String?
    var rawPasteboard: CliperXRawPasteboardJSON?
}

private struct CliperXRawPasteboardJSON: Decodable {
    let items: [CliperXRawItemJSON]?
}

private struct CliperXRawItemJSON: Decodable {
    let representations: [CliperXRepresentationJSON]?
}

private struct CliperXRepresentationJSON: Decodable {
    let kind: String?
    let typeIdentifier: String?
    let payload: String?
}

// MARK: - Build ClipboardItem

private extension CliperXMigrationAdapter {
    func normalizedPayloadKind(_ json: CliperXPayloadJSON) -> String? {
        let k = json.kind ?? json.bind
        guard let k else { return nil }
        let trimmed = k.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func decodePayloadJSON(from blob: Data?) -> CliperXPayloadJSON? {
        guard let blob, !blob.isEmpty else { return nil }
        let jsonData: Data
        if blob.first == 0x01, blob.count > 1 {
            jsonData = blob.subdata(in: 1..<blob.count)
        } else {
            jsonData = blob
        }
        return try? JSONDecoder().decode(CliperXPayloadJSON.self, from: jsonData)
    }

    func uuidString(fromZID data: Data?) -> String {
        guard let data, data.count == 16 else {
            return UUID().uuidString
        }
        let u = (
            data[0], data[1], data[2], data[3],
            data[4], data[5], data[6], data[7],
            data[8], data[9], data[10], data[11],
            data[12], data[13], data[14], data[15]
        )
        return UUID(uuid: u).uuidString
    }

    func unixTimestamp(fromReferenceDate t: Double) -> Int64 {
        Int64(Date(timeIntervalSinceReferenceDate: t).timeIntervalSince1970)
    }

    func payloadsDirectory(_ supportDir: URL) -> URL {
        supportDir.appendingPathComponent("Payloads", isDirectory: true)
    }

    func resolvePathString(_ path: String, supportDir: URL) -> URL {
        if path.hasPrefix("/") {
            return URL(fileURLWithPath: path)
        }
        return payloadsDirectory(supportDir).appendingPathComponent(path)
    }

    func readPreviewData(previewPath: String?, imageData: Data?) -> Data? {
        if let previewPath, !previewPath.isEmpty,
           FileManager.default.fileExists(atPath: previewPath),
           let d = try? Data(contentsOf: URL(fileURLWithPath: previewPath), options: [.mappedIfSafe]),
           !d.isEmpty {
            return d
        }
        if let imageData {
            return ClipboardItem.generatePreviewThumbnailData(from: imageData, maxSize: 200)
        }
        return nil
    }

    func pasteboardTypeForImageFile(at url: URL) -> NSPasteboard.PasteboardType {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty, let ut = UTType(filenameExtension: ext), ut.conforms(to: .image) else {
            return .png
        }
        return NSPasteboard.PasteboardType(ut.identifier)
    }

    func base64Data(from rep: CliperXRepresentationJSON) -> Data? {
        guard let payload = rep.payload, !payload.isEmpty else { return nil }
        return Data(base64Encoded: payload, options: [.ignoreUnknownCharacters])
    }

    func firstRawRepresentationData(typeSubstring: String, json: CliperXPayloadJSON) -> Data? {
        guard let items = json.rawPasteboard?.items else { return nil }
        for item in items {
            guard let reps = item.representations else { continue }
            for rep in reps {
                let tid = rep.typeIdentifier ?? ""
                if tid.contains(typeSubstring), let data = base64Data(from: rep) {
                    return data
                }
            }
        }
        return nil
    }

    func loadFileData(pathString: String?, supportDir: URL) -> Data? {
        guard let pathString, !pathString.isEmpty else { return nil }
        let url = resolvePathString(pathString, supportDir: supportDir)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try? Data(contentsOf: url, options: [.mappedIfSafe])
    }

    func previewDataFromMaccyStyleRTF(_ attributed: NSAttributedString) -> Data? {
        let previewAttr = attributed.length > 250
            ? attributed.attributedSubstring(from: NSRange(location: 0, length: 250))
            : attributed
        return previewAttr.toData(with: .rtf)
    }

    func htmlToRTFResolved(htmlData: Data) -> (data: Data, preview: Data?, searchText: String, contentLength: Int)? {
        guard let attributed = NSAttributedString(
            html: htmlData,
            documentAttributes: nil
        ) else {
            return nil
        }
        let text = attributed.string
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let rtfData = attributed.toData(with: .rtf) {
            let preview = previewDataFromMaccyStyleRTF(attributed)
            return (rtfData, preview, text, attributed.length)
        }
        if let utf8 = text.data(using: .utf8) {
            let preview = previewDataFromMaccyStyleRTF(NSAttributedString(string: text))
            return (utf8, preview, text, attributed.length)
        }
        return nil
    }

    func buildClipboardItem(
        row: CliperXRow,
        supportDir: URL,
        appCache: inout [String: CliperXAppInfo]
    ) async -> ClipboardItem? {
        let uniqueId = uuidString(fromZID: row.idBlob)
        let timestamp = unixTimestamp(fromReferenceDate: row.createdAtReference)
        let appInfo = await resolveAppInfo(bundleIdentifier: row.sourceBundleID, cache: &appCache)
        let appNameDeck: String
        if !appInfo.name.isEmpty {
            appNameDeck = appInfo.name
        } else if let n = row.sourceAppName, !n.isEmpty {
            appNameDeck = n
        } else {
            appNameDeck = row.sourceBundleID ?? ""
        }

        guard let payload = decodePayloadJSON(from: row.payloadBlob) else {
            return fallbackSummaryItem(row: row, uniqueId: uniqueId, timestamp: timestamp, appPath: appInfo.path, appName: appNameDeck)
        }

        // Code + plainText: keep as string so detectItemType → .code
        if row.typeRaw == "code" {
            let pt = payload.plainText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !pt.isEmpty, let data = pt.data(using: .utf8) {
                return ClipboardItem(
                    pasteboardType: .string,
                    data: data,
                    previewData: nil,
                    timestamp: timestamp,
                    appPath: appInfo.path,
                    appName: appNameDeck,
                    searchText: pt,
                    contentLength: (pt as NSString).length,
                    tagId: -1,
                    isTemporary: false,
                    uniqueId: uniqueId
                )
            }
        }

        let kind = normalizedPayloadKind(payload)

        if kind == "text", let text = payload.text {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let data = text.data(using: .utf8) else { return nil }
            return ClipboardItem(
                pasteboardType: .string,
                data: data,
                previewData: nil,
                timestamp: timestamp,
                appPath: appInfo.path,
                appName: appNameDeck,
                searchText: text,
                contentLength: (text as NSString).length,
                tagId: -1,
                isTemporary: false,
                uniqueId: uniqueId
            )
        }

        if kind == "url", let urlStr = payload.url {
            let trimmed = urlStr.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let data = urlStr.data(using: .utf8) else { return nil }
            return ClipboardItem(
                pasteboardType: .string,
                data: data,
                previewData: nil,
                timestamp: timestamp,
                appPath: appInfo.path,
                appName: appNameDeck,
                searchText: urlStr,
                contentLength: (urlStr as NSString).length,
                tagId: -1,
                isTemporary: false,
                uniqueId: uniqueId
            )
        }

        if kind == "image", let pathStr = payload.path {
            let fileURL = resolvePathString(pathStr, supportDir: supportDir)
            guard let imageData = try? Data(contentsOf: fileURL, options: [.mappedIfSafe]), !imageData.isEmpty else {
                return nil
            }
            let preview = readPreviewData(previewPath: row.previewPath, imageData: imageData)
            let pbType = pasteboardTypeForImageFile(at: fileURL)
            return ClipboardItem(
                pasteboardType: pbType,
                data: imageData,
                previewData: preview,
                timestamp: timestamp,
                appPath: appInfo.path,
                appName: appNameDeck,
                searchText: row.textSummary ?? "",
                contentLength: imageData.count,
                tagId: -1,
                isTemporary: false,
                uniqueId: uniqueId
            )
        }

        if kind == "files" || kind == "file" {
            let paths = payload.files ?? []
            guard !paths.isEmpty,
                  let data = paths.joined(separator: "\n").data(using: .utf8) else {
                return nil
            }
            return ClipboardItem(
                pasteboardType: .fileURL,
                data: data,
                previewData: nil,
                timestamp: timestamp,
                appPath: appInfo.path,
                appName: appNameDeck,
                searchText: ClipboardItem.searchTextForFilePaths(paths),
                contentLength: data.count,
                tagId: -1,
                isTemporary: false,
                uniqueId: uniqueId
            )
        }

        // RTF (explicit format or rich text file)
        if payload.format?.lowercased() == "rtf" {
            var rtfData = loadFileData(pathString: payload.path, supportDir: supportDir)
            if rtfData == nil {
                rtfData = firstRawRepresentationData(typeSubstring: "rtf", json: payload)
            }
            if let rtfData,
               let attributed = NSAttributedString(with: rtfData, type: .rtf) {
                let text = attributed.string
                let effectiveSearch = payload.plainText ?? text
                guard !effectiveSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return fallbackSummaryItem(row: row, uniqueId: uniqueId, timestamp: timestamp, appPath: appInfo.path, appName: appNameDeck)
                }
                let previewData = previewDataFromMaccyStyleRTF(attributed)
                return makeRTFItem(
                    data: rtfData,
                    preview: previewData,
                    searchText: effectiveSearch,
                    length: attributed.length,
                    timestamp: timestamp,
                    appPath: appInfo.path,
                    appName: appNameDeck,
                    uniqueId: uniqueId
                )
            }
        }

        if payload.format?.lowercased() == "html" {
            var htmlData = loadFileData(pathString: payload.path, supportDir: supportDir)
            if htmlData == nil {
                htmlData = firstRawRepresentationData(typeSubstring: "html", json: payload)
            }
            if let htmlData,
               let resolved = htmlToRTFResolved(htmlData: htmlData) {
                return makeRTFItem(
                    data: resolved.data,
                    preview: resolved.preview,
                    searchText: resolved.searchText,
                    length: resolved.contentLength,
                    timestamp: timestamp,
                    appPath: appInfo.path,
                    appName: appNameDeck,
                    uniqueId: uniqueId
                )
            }
            if let pt = payload.plainText, !pt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let data = pt.data(using: .utf8) {
                return ClipboardItem(
                    pasteboardType: .string,
                    data: data,
                    previewData: nil,
                    timestamp: timestamp,
                    appPath: appInfo.path,
                    appName: appNameDeck,
                    searchText: pt,
                    contentLength: (pt as NSString).length,
                    tagId: -1,
                    isTemporary: false,
                    uniqueId: uniqueId
                )
            }
        }

        // richText / unknown with path only
        if let pathStr = payload.path, !pathStr.isEmpty {
            let lower = pathStr.lowercased()
            if lower.hasSuffix(".rtf"),
               let rtfData = loadFileData(pathString: pathStr, supportDir: supportDir),
               let attributed = NSAttributedString(with: rtfData, type: .rtf) {
                let text = payload.plainText ?? attributed.string
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return fallbackSummaryItem(row: row, uniqueId: uniqueId, timestamp: timestamp, appPath: appInfo.path, appName: appNameDeck)
                }
                return makeRTFItem(
                    data: rtfData,
                    preview: previewDataFromMaccyStyleRTF(attributed),
                    searchText: text,
                    length: attributed.length,
                    timestamp: timestamp,
                    appPath: appInfo.path,
                    appName: appNameDeck,
                    uniqueId: uniqueId
                )
            }
            if lower.hasSuffix(".html") || lower.hasSuffix(".htm"),
               let htmlData = loadFileData(pathString: pathStr, supportDir: supportDir),
               let resolved = htmlToRTFResolved(htmlData: htmlData) {
                return makeRTFItem(
                    data: resolved.data,
                    preview: resolved.preview,
                    searchText: resolved.searchText,
                    length: resolved.contentLength,
                    timestamp: timestamp,
                    appPath: appInfo.path,
                    appName: appNameDeck,
                    uniqueId: uniqueId
                )
            }
        }

        return fallbackSummaryItem(row: row, uniqueId: uniqueId, timestamp: timestamp, appPath: appInfo.path, appName: appNameDeck)
    }

    func makeRTFItem(
        data: Data,
        preview: Data?,
        searchText: String,
        length: Int,
        timestamp: Int64,
        appPath: String,
        appName: String,
        uniqueId: String
    ) -> ClipboardItem {
        ClipboardItem(
            pasteboardType: .rtf,
            data: data,
            previewData: preview,
            timestamp: timestamp,
            appPath: appPath,
            appName: appName,
            searchText: searchText,
            contentLength: length,
            tagId: -1,
            isTemporary: false,
            uniqueId: uniqueId
        )
    }

    func fallbackSummaryItem(
        row: CliperXRow,
        uniqueId: String,
        timestamp: Int64,
        appPath: String,
        appName: String
    ) -> ClipboardItem? {
        guard let summary = row.textSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty,
              let data = summary.data(using: .utf8) else {
            log.debug("CliperX import skipped row pk=\(row.pk) (no decodable payload or summary)")
            return nil
        }
        return ClipboardItem(
            pasteboardType: .string,
            data: data,
            previewData: nil,
            timestamp: timestamp,
            appPath: appPath,
            appName: appName,
            searchText: summary,
            contentLength: (summary as NSString).length,
            tagId: -1,
            isTemporary: false,
            uniqueId: uniqueId
        )
    }

    func resolveAppInfo(bundleIdentifier: String?, cache: inout [String: CliperXAppInfo]) async -> CliperXAppInfo {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else {
            return CliperXAppInfo(path: "", name: "")
        }
        if let cached = cache[bundleIdentifier] {
            return cached
        }
        let resolved = await MainActor.run { () -> CliperXAppInfo in
            guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
                return CliperXAppInfo(path: "", name: "")
            }
            let path = appURL.path
            let name = Bundle(url: appURL)?.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? Bundle(url: appURL)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? appURL.deletingPathExtension().lastPathComponent
            return CliperXAppInfo(path: path, name: name)
        }
        cache[bundleIdentifier] = resolved
        return resolved
    }

    func flushBatch(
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

// MARK: - SQLite

private extension CliperXMigrationAdapter {
    func openDatabase(path: String) throws -> OpaquePointer {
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

    func prepareStatement(_ db: OpaquePointer, sql: String) throws -> OpaquePointer {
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

    func fetchImportableCount(in db: OpaquePointer) throws -> Int {
        let sql = "SELECT COUNT(*) FROM ZCLIPBOARDITEM WHERE ZDELETEDAT IS NULL AND ZTRASHEDAT IS NULL"
        let statement = try prepareStatement(db, sql: sql)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw MigrationError.queryFailed("count failed")
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    func parseRow(statement: OpaquePointer) -> CliperXRow {
        let pk = sqlite3_column_int64(statement, 0)
        let created = sqlite3_column_double(statement, 1)
        let typeRaw: String = sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? ""

        let textSummary: String? = {
            guard sqlite3_column_type(statement, 3) != SQLITE_NULL,
                  let c = sqlite3_column_text(statement, 3) else { return nil }
            return String(cString: c)
        }()

        let previewPath: String? = {
            guard sqlite3_column_type(statement, 4) != SQLITE_NULL,
                  let c = sqlite3_column_text(statement, 4) else { return nil }
            return String(cString: c)
        }()

        let sourceAppName: String? = {
            guard sqlite3_column_type(statement, 5) != SQLITE_NULL,
                  let c = sqlite3_column_text(statement, 5) else { return nil }
            return String(cString: c)
        }()

        let sourceBundleID: String? = {
            guard sqlite3_column_type(statement, 6) != SQLITE_NULL,
                  let c = sqlite3_column_text(statement, 6) else { return nil }
            return String(cString: c)
        }()

        let idBlob: Data? = {
            guard sqlite3_column_type(statement, 7) != SQLITE_NULL,
                  let blob = sqlite3_column_blob(statement, 7) else { return nil }
            let len = Int(sqlite3_column_bytes(statement, 7))
            return Data(bytes: blob, count: len)
        }()

        let payloadBlob: Data? = {
            guard sqlite3_column_type(statement, 8) != SQLITE_NULL,
                  let blob = sqlite3_column_blob(statement, 8) else { return nil }
            let len = Int(sqlite3_column_bytes(statement, 8))
            return Data(bytes: blob, count: len)
        }()

        return CliperXRow(
            pk: pk,
            createdAtReference: created,
            typeRaw: typeRaw,
            textSummary: textSummary,
            previewPath: previewPath,
            sourceAppName: sourceAppName,
            sourceBundleID: sourceBundleID,
            idBlob: idBlob,
            payloadBlob: payloadBlob
        )
    }
}
