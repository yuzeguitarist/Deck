// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation

extension PasteMigrationAdapter {
    private struct ResolvedContent {
        let pasteboardType: NSPasteboard.PasteboardType
        let data: Data
        let previewData: Data?
        let searchText: String
        let contentLength: Int
    }

    func buildClipboardItem(
        from row: SnippetRow,
        timestamp: Int64,
        pasteboardItems: [[String: Data]],
        appCache: inout [String: AppInfo]
    ) async -> ClipboardItem? {
        guard let resolved = resolveContent(
            pasteboardItems: pasteboardItems,
            title: row.title,
            path: row.path,
            urlData: row.urlData,
            imageData: row.imageData,
            previewBlob: row.previewData
        ) else {
            return nil
        }

        let appInfo = await resolveAppInfo(
            bundleIdentifier: row.sourceBundleId,
            appName: row.sourceAppName,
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

    func resolveAppInfo(
        bundleIdentifier: String?,
        appName: String?,
        cache: inout [String: AppInfo]
    ) async -> AppInfo {
        let nameFallback = appName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else {
            return AppInfo(path: "", name: nameFallback)
        }

        if let cached = cache[bundleIdentifier] {
            return cached
        }

        let resolved = await MainActor.run { () -> AppInfo in
            guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
                return AppInfo(path: "", name: nameFallback.isEmpty ? bundleIdentifier : nameFallback)
            }
            let path = appURL.path
            let name = Bundle(url: appURL)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? Bundle(url: appURL)?.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? appURL.deletingPathExtension().lastPathComponent
            let finalName = name.isEmpty ? nameFallback : name
            return AppInfo(path: path, name: finalName)
        }

        cache[bundleIdentifier] = resolved
        return resolved
    }

    /// Resolves the “best” clipboard representation from Paste’s stored pasteboard items.
    ///
    /// Priority order (roughly):
    /// 1) Images (prefer explicit image payloads)
    /// 2) Files (file URLs / explicit paths)
    /// 3) Rich text (RTF/RTFD)
    /// 4) HTML (converted to RTF or plain string)
    /// 5) Plain string / UTF-16 fallbacks
    /// 6) Archived URL blobs
    /// 7) Title fallback
    ///
    /// `previewBlob` comes from Paste’s preview column (if available) and is used when we cannot
    /// generate a better preview.
    private func resolveContent(
        pasteboardItems: [[String: Data]],
        title: String?,
        path: String?,
        urlData: Data?,
        imageData: Data?,
        previewBlob: Data?
    ) -> ResolvedContent? {
        let dataByType = mergePasteboardItems(pasteboardItems)

        if let imageCandidate = firstImagePayload(from: dataByType) {
            let preview = ClipboardItem.generatePreviewThumbnailData(from: imageCandidate.data, maxSize: 200)
            return ResolvedContent(
                pasteboardType: imageCandidate.type,
                data: imageCandidate.data,
                previewData: preview,
                searchText: "",
                contentLength: imageCandidate.data.count
            )
        }

        if let imageData, !imageData.isEmpty {
            let type = detectImageType(from: imageData)
            let preview = previewBlob ?? ClipboardItem.generatePreviewThumbnailData(from: imageData, maxSize: 200)
            return ResolvedContent(
                pasteboardType: type,
                data: imageData,
                previewData: preview,
                searchText: "",
                contentLength: imageData.count
            )
        }

        let filePaths = resolveFilePaths(from: dataByType, explicitPath: path)
        if !filePaths.isEmpty, let data = filePaths.joined(separator: "\n").data(using: .utf8) {
            return ResolvedContent(
                pasteboardType: .fileURL,
                data: data,
                previewData: nil,
                searchText: ClipboardItem.searchTextForFilePaths(filePaths),
                contentLength: data.count
            )
        }

        if let rtfPayload = firstData(for: Self.richTextTypes, from: dataByType),
           let attributed = NSAttributedString(with: rtfPayload.data, type: rtfPayload.type) {
            let text = attributed.string
            if !normalizedPlainText(text).isEmpty {
                let preview = previewData(from: attributed, type: NSPasteboard.PasteboardType.rtf)
                return ResolvedContent(
                    pasteboardType: rtfPayload.type,
                    data: rtfPayload.data,
                    previewData: preview,
                    searchText: text,
                    contentLength: attributed.length
                )
            }
        }

        if let htmlData = dataByType[Self.htmlType]?.first,
           let attributed = NSAttributedString(html: htmlData, documentAttributes: nil) {
            let text = attributed.string
            if !normalizedPlainText(text).isEmpty {
                if let rtfData = attributed.toData(with: .rtf) {
                    let preview = previewData(from: attributed, type: NSPasteboard.PasteboardType.rtf)
                    return ResolvedContent(
                        pasteboardType: .rtf,
                        data: rtfData,
                        previewData: preview,
                        searchText: text,
                        contentLength: attributed.length
                    )
                }
                if let data = text.data(using: .utf8) {
                    let preview = previewData(from: NSAttributedString(string: text), type: NSPasteboard.PasteboardType.string)
                    return ResolvedContent(
                        pasteboardType: .string,
                        data: data,
                        previewData: preview,
                        searchText: text,
                        contentLength: text.count
                    )
                }
            }
        }

        if let text = resolvePlainText(from: dataByType) {
            let normalized = normalizedPlainText(text)
            if !normalized.isEmpty, let data = text.data(using: .utf8) {
                let preview = previewData(from: NSAttributedString(string: text), type: NSPasteboard.PasteboardType.string)
                return ResolvedContent(
                    pasteboardType: .string,
                    data: data,
                    previewData: preview,
                    searchText: text,
                    contentLength: text.count
                )
            }
        }

        if let urlData, let urlString = decodeArchivedURL(urlData) {
            if let data = urlString.data(using: .utf8) {
                let preview = previewData(from: NSAttributedString(string: urlString), type: NSPasteboard.PasteboardType.string)
                return ResolvedContent(
                    pasteboardType: .string,
                    data: data,
                    previewData: preview,
                    searchText: urlString,
                    contentLength: urlString.count
                )
            }
        }

        if let title {
            let normalized = normalizedPlainText(title)
            if !normalized.isEmpty, let data = title.data(using: .utf8) {
                let preview = previewData(from: NSAttributedString(string: title), type: NSPasteboard.PasteboardType.string)
                return ResolvedContent(
                    pasteboardType: .string,
                    data: data,
                    previewData: preview,
                    searchText: title,
                    contentLength: title.count
                )
            }
        }

        return nil
    }

    private func mergePasteboardItems(_ items: [[String: Data]]) -> [String: [Data]] {
        var merged: [String: [Data]] = [:]
        for payload in items {
            for (type, data) in payload where !Self.transientTypes.contains(type) {
                merged[type, default: []].append(data)
            }
        }
        return merged
    }

    private func firstImagePayload(from dataByType: [String: [Data]]) -> (type: NSPasteboard.PasteboardType, data: Data)? {
        for (typeRaw, type) in Self.imageTypeMap {
            if let data = dataByType[typeRaw]?.first, !data.isEmpty {
                return (type, data)
            }
        }
        return nil
    }

    private func firstData(
        for types: [NSPasteboard.PasteboardType],
        from dataByType: [String: [Data]]
    ) -> (type: NSPasteboard.PasteboardType, data: Data)? {
        for type in types {
            if let data = dataByType[type.rawValue]?.first, !data.isEmpty {
                return (type, data)
            }
        }
        return nil
    }

    private func resolvePlainText(from dataByType: [String: [Data]]) -> String? {
        if let data = dataByType[Self.stringType]?.first,
           let text = String(data: data, encoding: .utf8) {
            return text
        }

        let utf16Candidates = [
            "public.utf16-external-plain-text",
            "public.utf16-plain-text"
        ]

        for key in utf16Candidates {
            if let data = dataByType[key]?.first {
                if let text = String(data: data, encoding: .utf16) {
                    return text
                }
                if let text = String(data: data, encoding: .utf16LittleEndian) {
                    return text
                }
                if let text = String(data: data, encoding: .utf16BigEndian) {
                    return text
                }
            }
        }

        return nil
    }

    func resolveFilePaths(from dataByType: [String: [Data]], explicitPath: String?) -> [String] {
        var paths: [String] = []

        if let explicitPath, !explicitPath.isEmpty {
            let parts = explicitPath.split(whereSeparator: \.isNewline).map { String($0) }
            paths.append(contentsOf: parts.isEmpty ? [explicitPath] : parts)
        }

        if paths.isEmpty, let fileURLData = dataByType[Self.fileURLType] {
            var resolved: [String] = []
            var unresolved: [String] = []
            for data in fileURLData {
                if let url = URL(dataRepresentation: data, relativeTo: nil, isAbsolute: true) {
                    let path = url.path
                    if FileManager.default.fileExists(atPath: path) {
                        resolved.append(path)
                    } else {
                        unresolved.append(path)
                    }
                    continue
                }

                if let raw = String(data: data, encoding: .utf8),
                   let url = URL(string: raw), url.isFileURL {
                    let path = url.path
                    if FileManager.default.fileExists(atPath: path) {
                        resolved.append(path)
                    } else {
                        unresolved.append(path)
                    }
                }
            }

            paths = !resolved.isEmpty ? resolved : unresolved
        }

        return paths
    }

    private func previewData(from attributed: NSAttributedString, type: NSPasteboard.PasteboardType) -> Data? {
        let previewAttr = attributed.length > 250
            ? attributed.attributedSubstring(from: NSRange(location: 0, length: 250))
            : attributed
        return previewAttr.toData(with: type)
    }

    func normalizedPlainText(_ text: String) -> String {
        let stripped = text
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension PasteMigrationAdapter {
    private func detectImageType(from data: Data) -> NSPasteboard.PasteboardType {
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
        return .png
    }
}
