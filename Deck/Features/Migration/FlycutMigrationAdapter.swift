// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation

final class FlycutMigrationAdapter: ClipboardMigrationAdapter {
    var displayName: String { "Flycut" }

    private struct FlycutClip {
        let contents: String
        let appName: String?
        let appBundleURL: String?
        let timestamp: Int64
    }

    private struct AppInfo {
        let path: String
        let name: String
    }

    func storageURL() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates: [URL] = [
            home.appending(path: "Library/Preferences/com.generalarcade.flycut.plist"),
            home.appending(path: "Library/Containers/com.generalarcade.flycut/Data/Library/Preferences/com.generalarcade.flycut.plist")
        ]

        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            return url
        }

        return nil
    }

    func scanItemCount() async throws -> Int {
        guard let store = loadStore() else {
            throw MigrationError.sourceNotFound
        }
        return store.count
    }

    func importItems(progress: @escaping (ClipboardMigrationProgress) -> Void) async throws -> Int {
        guard let clips = loadStore() else {
            throw MigrationError.sourceNotFound
        }

        let total = clips.count
        var imported = 0
        var lastProgressUpdate = 0
        var appCache: [String: AppInfo] = [:]
        let now = Int64(Date().timeIntervalSince1970)
        var pendingItems: [ClipboardItem] = []
        let batchSize = 75

        for (index, clip) in clips.enumerated() {
            if Task.isCancelled { break }

            let timestamp = clip.timestamp > 0 ? clip.timestamp : (now - Int64(index))
            if let item = await buildClipboardItem(from: clip, timestamp: timestamp, appCache: &appCache) {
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

// MARK: - Data Parsing

private extension FlycutMigrationAdapter {
    private func loadStore() -> [FlycutClip]? {
        guard let url = storageURL(),
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let root = plist as? [String: Any] else {
            return nil
        }

        guard let store = root["store"] as? [String: Any] else {
            // Flycut may not persist history until it is enabled; treat as empty instead of failure.
            return []
        }

        let mainList = dictionaryArray(from: store["jcList"])
        let favoritesList = dictionaryArray(from: store["favoritesList"])

        let combined = mainList + favoritesList
        guard !combined.isEmpty else { return [] }

        var seen = Set<String>()
        var clips: [FlycutClip] = []

        for entry in combined {
            guard let contents = entry["Contents"] as? String,
                  !contents.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }

            let appName = entry["AppLocalizedName"] as? String
            let appBundleURL = entry["AppBundleURL"] as? String
            let timestamp = parseTimestamp(entry["Timestamp"])

            let key = "\(contents)||\(timestamp)"
            guard !seen.contains(key) else { continue }
            seen.insert(key)

            clips.append(FlycutClip(
                contents: contents,
                appName: appName,
                appBundleURL: appBundleURL,
                timestamp: timestamp
            ))
        }

        return clips
    }

    private func dictionaryArray(from value: Any?) -> [[String: Any]] {
        if let array = value as? [[String: Any]] {
            return array
        }
        if let array = value as? [NSDictionary] {
            return array.compactMap { $0 as? [String: Any] }
        }
        return []
    }

    private func parseTimestamp(_ value: Any?) -> Int64 {
        if let number = value as? NSNumber {
            return number.int64Value
        }
        if let string = value as? String, let doubleValue = Double(string) {
            return Int64(doubleValue)
        }
        return 0
    }

    private func buildClipboardItem(
        from clip: FlycutClip,
        timestamp: Int64,
        appCache: inout [String: AppInfo]
    ) async -> ClipboardItem? {
        guard let data = clip.contents.data(using: .utf8) else { return nil }

        let attributed = NSAttributedString(string: clip.contents)
        let previewData = attributed.toData(with: .string)

        let appInfo = await resolveAppInfo(bundleURLString: clip.appBundleURL, appName: clip.appName, cache: &appCache)

        return ClipboardItem(
            pasteboardType: .string,
            data: data,
            previewData: previewData,
            timestamp: timestamp,
            appPath: appInfo.path,
            appName: appInfo.name,
            searchText: clip.contents,
            contentLength: clip.contents.count,
            tagId: -1,
            isTemporary: false
        )
    }

    private func resolveAppInfo(
        bundleURLString: String?,
        appName: String?,
        cache: inout [String: AppInfo]
    ) async -> AppInfo {
        let nameFallback = appName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let bundleURLString, !bundleURLString.isEmpty else {
            return AppInfo(path: "", name: nameFallback)
        }

        let expanded = (bundleURLString as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("file://")
            ? URL(string: expanded)
            : URL(fileURLWithPath: expanded)
        guard let resolvedURL = url else {
            return AppInfo(path: "", name: nameFallback)
        }

        let path = resolvedURL.path
        if let cached = cache[path] {
            return cached
        }

        let resolvedName = Bundle(url: resolvedURL)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle(url: resolvedURL)?.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? resolvedURL.deletingPathExtension().lastPathComponent
        let finalName = resolvedName.isEmpty ? nameFallback : resolvedName

        let info = AppInfo(path: path, name: finalName)
        cache[path] = info
        return info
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
