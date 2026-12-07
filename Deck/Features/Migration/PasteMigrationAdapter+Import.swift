// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import SQLite3

extension PasteMigrationAdapter {
    private struct IndexColumnSelection {
        let selectSQL: String
        let idIndex: Int32
        let contentIndex: Int32
        let typeIndex: Int32?
        let titleIndex: Int32?
        let appIndex: Int32?
        let timestampIndex: Int32?
        let orderColumn: String
    }

    /// Imports items from Paste’s legacy Core Data store (`Paste.db`).
    ///
    /// The legacy schema uses `ZSNIPPET` plus a blob table `ZSNIPPETDATA` (pasteboard payloads).
    /// We iterate rows, decode pasteboard items, map them to `ClipboardItem`s, and insert in batches.
    func importLegacy(from url: URL, progress: @escaping (ClipboardMigrationProgress) -> Void) async throws -> Int {
        let db = try openDatabase(path: url.path)
        defer { sqlite3_close(db) }

        guard tableExists(in: db, name: "ZSNIPPET"),
              tableExists(in: db, name: "ZSNIPPETDATA") else {
            throw MigrationError.schemaUnsupported
        }

        let total = try fetchCount(in: db, table: "ZSNIPPET")
        let externalDataDirectory = Self.coreDataExternalDataDirectory(for: url)
        let query = """
        SELECT s.Z_PK, s.ZCREATEDAT, s.ZTIMESTAMP, s.ZTITLE, s.ZTEXTLENGTH,
               s.ZNUMBEROFFILES, s.ZPATH, s.ZURL, s.ZIMAGE, s.ZPREVIEW,
               d.ZPASTEBOARDITEMS, a.ZBUNDLEIDENTIFIER, a.ZNAME
        FROM ZSNIPPET s
        LEFT JOIN ZSNIPPETDATA d ON d.Z_PK = s.ZDATA
        LEFT JOIN ZAPPLICATION a ON a.Z_PK = s.ZSOURCEAPPLICATION
        ORDER BY s.Z_PK
        """

        let statement = try prepareStatement(db, sql: query)
        defer { sqlite3_finalize(statement) }

        var imported = 0
        var lastProgressUpdate = 0
        var appCache: [String: AppInfo] = [:]
        var pendingItems: [ClipboardItem] = []
        let batchSize = 75
        let now = Int64(Date().timeIntervalSince1970)

        while sqlite3_step(statement) == SQLITE_ROW {
            if Task.isCancelled { break }

            let row = parseRow(statement: statement, externalDataDirectory: externalDataDirectory)
            let timestamp = resolveTimestamp(createdAt: row.createdAt, updatedAt: row.timestamp, fallback: now)
            let items = parsePasteboardItems(row.pasteboardItems)

            if let clipboardItem = await buildClipboardItem(
                from: row,
                timestamp: timestamp,
                pasteboardItems: items,
                appCache: &appCache
            ) {
                pendingItems.append(clipboardItem)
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

    /// Imports items from Paste’s modern storage.
    ///
    /// - `index.sqlite` provides the main list of items (id/content/type/title/app/timestamp).
    /// - `db.sqlite` (if present) is used to enrich items with source app metadata.
    ///
    /// We dynamically detect which columns exist in `items` to stay resilient across Paste versions.
    func importModern(
        indexURL: URL,
        dbURL: URL?,
        progress: @escaping (ClipboardMigrationProgress) -> Void
    ) async throws -> Int {
        let indexDB = try openDatabase(path: indexURL.path)
        defer { sqlite3_close(indexDB) }

        guard tableExists(in: indexDB, name: "items") else {
            throw MigrationError.schemaUnsupported
        }

        let columnSet = Set(try fetchColumns(in: indexDB, table: "items"))
        guard let selection = buildIndexSelection(available: columnSet) else {
            throw MigrationError.schemaUnsupported
        }

        let query = "SELECT \(selection.selectSQL) FROM items ORDER BY \(selection.orderColumn) DESC"
        let statement = try prepareStatement(indexDB, sql: query)
        defer { sqlite3_finalize(statement) }

        let total = try fetchCount(in: indexDB, table: "items")
        var imported = 0
        var lastProgressUpdate = 0
        var appCache: [String: AppInfo] = [:]
        var pendingItems: [ClipboardItem] = []
        let batchSize = 75
        let now = Int64(Date().timeIntervalSince1970)
        let sourceMap = loadModernSources(from: dbURL)

        while sqlite3_step(statement) == SQLITE_ROW {
            if Task.isCancelled { break }

            guard let row = parseIndexRow(statement: statement, selection: selection) else {
                continue
            }

            let timestamp = resolveTimestamp(raw: row.timestamp, fallback: now)
            let sourceInfo = sourceMap[row.identifier]

            if let clipboardItem = await buildClipboardItem(
                from: row,
                timestamp: timestamp,
                sourceInfo: sourceInfo,
                appCache: &appCache
            ) {
                pendingItems.append(clipboardItem)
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

    /// Builds a SELECT projection for `items` by matching known column name variants.
    ///
    /// Paste has changed column names across versions; this method allows us to locate the minimum
    /// required columns (`id` + `content`) and optionally pull richer fields when available.
    private func buildIndexSelection(available: Set<String>) -> IndexColumnSelection? {
        let lowered = Dictionary(uniqueKeysWithValues: available.map { ($0.lowercased(), $0) })
        func pick(_ candidates: [String]) -> String? {
            for name in candidates {
                if let match = lowered[name.lowercased()] {
                    return match
                }
            }
            return nil
        }

        guard let idColumn = pick(["id", "identifier", "uuid"]),
              let contentColumn = pick(["content", "text", "value"]) else {
            return nil
        }

        let typeColumn = pick(["type", "item_type", "rawtype"])
        let titleColumn = pick(["title", "name"])
        let appColumn = pick(["app", "application", "source_app"])
        let timestampColumn = pick(["timestamp", "created_at", "createdat"])

        var columns: [String] = []
        var index: Int32 = 0

        let idIndex = index
        columns.append(idColumn)
        index += 1

        let contentIndex = index
        columns.append(contentColumn)
        index += 1

        var typeIndex: Int32?
        if let typeColumn {
            typeIndex = index
            columns.append(typeColumn)
            index += 1
        }

        var titleIndex: Int32?
        if let titleColumn {
            titleIndex = index
            columns.append(titleColumn)
            index += 1
        }

        var appIndex: Int32?
        if let appColumn {
            appIndex = index
            columns.append(appColumn)
            index += 1
        }

        var timestampIndex: Int32?
        if let timestampColumn {
            timestampIndex = index
            columns.append(timestampColumn)
            index += 1
        }

        let selectSQL = columns.joined(separator: ", ")
        let orderColumn = timestampColumn ?? idColumn

        return IndexColumnSelection(
            selectSQL: selectSQL,
            idIndex: idIndex,
            contentIndex: contentIndex,
            typeIndex: typeIndex,
            titleIndex: titleIndex,
            appIndex: appIndex,
            timestampIndex: timestampIndex,
            orderColumn: orderColumn
        )
    }

    /// Parses a row from the modern `items` table using the indices computed by `buildIndexSelection`.
    /// Returns nil if required fields are missing.
    private func parseIndexRow(statement: OpaquePointer, selection: IndexColumnSelection) -> IndexRow? {
        guard let identifier = decodedStringValue(statement, index: selection.idIndex),
              !identifier.isEmpty,
              let content = decodedStringValue(statement, index: selection.contentIndex) else {
            return nil
        }

        let type = selection.typeIndex.flatMap { decodedStringValue(statement, index: $0) }
        let title = selection.titleIndex.flatMap { decodedStringValue(statement, index: $0) }
        let app = selection.appIndex.flatMap { decodedStringValue(statement, index: $0) }
        let timestamp = selection.timestampIndex.flatMap { doubleValue(statement, index: $0) }

        return IndexRow(
            identifier: identifier,
            type: type,
            content: content,
            title: title,
            app: app,
            timestamp: timestamp
        )
    }

    /// Converts an index row (modern storage) into a Deck `ClipboardItem`.
    ///
    /// Special handling:
    /// - `file/files` types are converted into newline-delimited file paths.
    /// - Otherwise we fall back to plain text.
    private func buildClipboardItem(
        from row: IndexRow,
        timestamp: Int64,
        sourceInfo: ModernSource?,
        appCache: inout [String: AppInfo]
    ) async -> ClipboardItem? {
        let rawType = row.type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let appNameFallback = sourceInfo?.appName ?? row.app
        let appInfo = await resolveAppInfo(
            bundleIdentifier: sourceInfo?.bundleIdentifier,
            appName: appNameFallback,
            cache: &appCache
        )

        if rawType == "file" || rawType == "files" {
            let filePaths = resolveFilePaths(from: row.content)
            if !filePaths.isEmpty, let data = filePaths.joined(separator: "\n").data(using: .utf8) {
                return ClipboardItem(
                    pasteboardType: .fileURL,
                    data: data,
                    previewData: nil,
                    timestamp: timestamp,
                    appPath: appInfo.path,
                    appName: appInfo.name,
                    searchText: ClipboardItem.searchTextForFilePaths(filePaths),
                    contentLength: data.count,
                    tagId: -1,
                    isTemporary: false
                )
            }
        }

        var candidates: [String] = [row.content]
        if let title = row.title { candidates.append(title) }
        let textCandidate = candidates.first { !normalizedPlainText($0).isEmpty }

        guard let text = textCandidate, let data = text.data(using: .utf8) else { return nil }
        let previewData = NSAttributedString(string: text).toData(with: NSPasteboard.PasteboardType.string)

        return ClipboardItem(
            pasteboardType: .string,
            data: data,
            previewData: previewData,
            timestamp: timestamp,
            appPath: appInfo.path,
            appName: appInfo.name,
            searchText: text,
            contentLength: text.count,
            tagId: -1,
            isTemporary: false
        )
    }

    private func resolveFilePaths(from raw: String) -> [String] {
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

    /// Loads a mapping from Paste item identifier -> (bundle id, app name) from the modern `db.sqlite`.
    ///
    /// This database is optional; when missing we still import using whatever is present in `index.sqlite`.
    private func loadModernSources(from dbURL: URL?) -> [String: ModernSource] {
        guard let dbURL else { return [:] }
        guard let db = try? openDatabase(path: dbURL.path) else { return [:] }
        defer { sqlite3_close(db) }

        guard tableExists(in: db, name: "ZITEMENTITY"),
              tableExists(in: db, name: "ZAPPLICATIONENTITY") else {
            return [:]
        }

        let appColumns = Set((try? fetchColumns(in: db, table: "ZAPPLICATIONENTITY")) ?? [])
        let bundleColumn = appColumns.contains("ZBUNDLEIDENTIFIER")
            ? "ZBUNDLEIDENTIFIER"
            : (appColumns.contains("ZBUNDLEID") ? "ZBUNDLEID" : nil)
        let nameColumn = appColumns.contains("ZNAME")
            ? "ZNAME"
            : (appColumns.contains("ZDISPLAYNAME") ? "ZDISPLAYNAME" : nil)

        guard bundleColumn != nil || nameColumn != nil else { return [:] }

        var selectParts = ["i.ZIDENTIFIER"]
        if let bundleColumn {
            selectParts.append("a.\(bundleColumn)")
        }
        if let nameColumn {
            selectParts.append("a.\(nameColumn)")
        }

        let query = """
        SELECT \(selectParts.joined(separator: ", "))
        FROM ZITEMENTITY i
        LEFT JOIN ZAPPLICATIONENTITY a ON a.Z_PK = i.ZSOURCEAPPLICATION
        """

        guard let statement = try? prepareStatement(db, sql: query) else { return [:] }
        defer { sqlite3_finalize(statement) }

        var sources: [String: ModernSource] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let identifier = decodedStringValue(statement, index: 0),
                  !identifier.isEmpty else {
                continue
            }

            let bundleId = bundleColumn != nil ? decodedStringValue(statement, index: 1) : nil
            let nameIndex: Int32 = bundleColumn != nil ? 2 : 1
            let name = nameColumn != nil ? decodedStringValue(statement, index: nameIndex) : nil

            sources[identifier] = ModernSource(bundleIdentifier: bundleId, appName: name)
        }

        return sources
    }
}

private extension PasteMigrationAdapter {
    /// Converts Paste timestamps into a Unix timestamp in seconds.
    ///
    /// Paste timestamps may be:
    /// - milliseconds since Unix epoch
    /// - seconds since Unix epoch
    /// - seconds since Apple reference date (2001-01-01)
    ///
    /// We detect the likely unit/range and normalize.
    private func resolveTimestamp(createdAt: Double, updatedAt: Double, fallback: Int64) -> Int64 {
        let raw = updatedAt > 0 ? updatedAt : createdAt
        return resolveTimestamp(raw: raw, fallback: fallback)
    }

    private func resolveTimestamp(raw: Double?, fallback: Int64) -> Int64 {
        guard let raw, raw > 0 else { return fallback }
        let normalized: Double
        if raw > 1_000_000_000_000 {
            normalized = raw / 1000.0
        } else {
            normalized = raw
        }

        let date: Date
        if normalized > 1_000_000_000 {
            date = Date(timeIntervalSince1970: normalized)
        } else {
            date = Date(timeIntervalSinceReferenceDate: normalized)
        }
        return Int64(date.timeIntervalSince1970)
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
