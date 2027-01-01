// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuickLookThumbnailing

extension ClipboardItem {
    /// What VoiceOver says before the content of a card, for the mark that is on it.
    var spokenMark: String { isImportant ? String(localized: "重要") + ", " : "" }

    var url: URL? {
        analysisLock.lock()
        if urlChecked {
            let cached = cachedURL
            analysisLock.unlock()
            return cached
        }
        analysisLock.unlock()

        let result: URL?
        if pasteboardType == .string || itemType == .url {
            result = searchText.asCompleteURL()
        } else {
            result = nil
        }

        analysisLock.lock()
        cachedURL = result
        urlChecked = true
        analysisLock.unlock()
        return result
    }

    var displayTitle: String? {
        let trimmed = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, !trimmed.isEmpty else { return nil }
        return trimmed
    }

    var searchableText: String {
        var parts: [String] = []
        if let title = displayTitle {
            parts.append(title)
        }
        if !searchText.isEmpty {
            parts.append(searchText)
        }
        if !appName.isEmpty {
            parts.append(appName)
        }
        return parts.joined(separator: "\n")
    }

    /// File-system path that should be used for the source/app icon in list, card and preview chrome.
    ///
    /// Some Deck-owned sources are not real apps/files (for example `ios-sync://iphone`) or are
    /// LAN receive records with no sender-side bundle path. Passing those pseudo paths to
    /// `NSWorkspace` makes macOS render a generic document icon, so route Deck-owned sources back
    /// to Deck's own app bundle icon.
    var sourceIconFilePath: String? {
        if usesDeckApplicationSourceIcon {
            return Bundle.main.bundlePath
        }

        let trimmedPath = appPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return nil }

        if let url = URL(string: trimmedPath), url.isFileURL {
            return url.path
        }

        // Avoid treating custom URL schemes as file paths; those would fall back to the generic
        // document icon. Known Deck-owned schemes are handled by `usesDeckApplicationSourceIcon`.
        if trimmedPath.contains("://") {
            return nil
        }

        return trimmedPath
    }

    private var usesDeckApplicationSourceIcon: Bool {
        if receivedFromLAN {
            return true
        }

        let trimmedPath = appPath.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmedPath.hasPrefix("ios-sync://") || trimmedPath.hasPrefix("deckclip://") {
            return true
        }

        let trimmedName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercasedName = trimmedName.lowercased()
        return lowercasedName == "deck"
            || lowercasedName == "deckclip"
            || lowercasedName.hasPrefix("deck ")
            || lowercasedName == "ios sync"
            || trimmedName == "iOS 同步"
    }

    var isUnsupported: Bool {
        pasteboardType == .deckUnsupported
    }

    var figmaClipboardPayload: FigmaClipboardPayload? {
        analysisLock.lock()
        if figmaPayloadChecked {
            let cached = cachedFigmaPayload
            analysisLock.unlock()
            return cached
        }
        analysisLock.unlock()

        let result = resolveFigmaPayload()
        analysisLock.lock()
        if result.shouldCache {
            figmaPayloadChecked = true
            cachedFigmaPayload = result.payload
        }
        analysisLock.unlock()
        return result.payload
    }

    var isFigmaClipboard: Bool {
        figmaClipboardPayload != nil
    }
    
    var colorValue: NSColor? {
        analysisLock.lock()
        if let cached = cachedColorValue {
            analysisLock.unlock()
            return cached
        }
        analysisLock.unlock()

        guard itemType == .color else { return nil }

        // Prefer normalized plain text when available (RTF/RTFD may not be UTF-8).
        let candidate = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        let result: NSColor?
        if let color = candidate.hexColor {
            result = color
        } else {
            let raw = (String(data: data, encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            result = raw.hexColor
        }

        analysisLock.lock()
        cachedColorValue = result
        analysisLock.unlock()
        return result
    }

    var filePaths: [String]? {
        analysisLock.lock()
        if let cached = cachedFilePaths {
            analysisLock.unlock()
            return cached
        }
        analysisLock.unlock()

        guard pasteboardType == .fileURL else { return nil }
        guard let urlString = String(data: data, encoding: .utf8) else { return nil }

        let paths = Self.parseClipboardFilePaths(urlString)
        analysisLock.lock()
        cachedFilePaths = paths
        analysisLock.unlock()
        return paths
    }

    nonisolated static func parseClipboardFilePaths(_ text: String) -> [String] {
        splitNewlineSeparated(text)
            .compactMap { (entry: String) -> String? in
                let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }

                // Handle both file URL strings (file://...) and plain paths.
                if let url = URL(string: trimmed), url.isFileURL {
                    return url.path
                }

                return trimmed
            }
            .filter { (path: String) in !path.isEmpty }
    }

    var normalizedFilePaths: [String] {
        analysisLock.lock()
        if let cached = cachedNormalizedFilePaths {
            analysisLock.unlock()
            return cached
        }
        analysisLock.unlock()

        guard let paths = filePaths else { return [] }
        let normalized = paths.map { Self.normalizeFilePath($0) }

        analysisLock.lock()
        cachedNormalizedFilePaths = normalized
        analysisLock.unlock()
        return normalized
    }

    /// Whether none of the copied files is there any more. Looks on the disk without holding up the caller.
    func isMissingOnDisk() async -> Bool {
        guard pasteboardType == .fileURL, !isMissingFile else { return false }
        let paths = normalizedFilePaths
        guard !paths.isEmpty else { return false }
        return await Task.detached(priority: .userInitiated) {
            !paths.contains { FileManager.default.fileExists(atPath: $0) }
        }.value
    }

    func isFileMissingOnDisk() -> Bool {
        guard pasteboardType == .fileURL else { return false }
        let paths = normalizedFilePaths
        guard !paths.isEmpty else { return false }
        return !paths.contains { FileManager.default.fileExists(atPath: $0) }
    }

    nonisolated static func normalizeFilePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("file://") else { return trimmed }
        if let url = URL(string: trimmed) { return url.path }
        let spaceEscaped = trimmed.replacingOccurrences(of: " ", with: "%20")
        if let url = URL(string: spaceEscaped) { return url.path }
        let stripped = trimmed.replacingOccurrences(of: "file://", with: "")
        return stripped.removingPercentEncoding ?? stripped
    }

    var primaryFilePath: String? {
        guard let paths = filePaths, let first = paths.first else { return nil }
        return Self.normalizeFilePath(first)
    }

    var imagePasteboardType: PasteboardType {
        if pasteboardType.isImage() {
            return pasteboardType
        }
        guard pasteboardType == .fileURL, let path = primaryFilePath else {
            return .png
        }
        let ext = (path as NSString).pathExtension.lowercased()
        if !ext.isEmpty, let type = UTType(filenameExtension: ext), type.conforms(to: .image) {
            return PasteboardType(type.identifier)
        }
        return .png
    }

    nonisolated static func hasNonWhitespace(_ text: String) -> Bool {
        let whitespace = CharacterSet.whitespacesAndNewlines
        return text.unicodeScalars.contains { !whitespace.contains($0) }
    }

    var imageOCRFilePrefix: String? {
        guard pasteboardType == .fileURL, let paths = filePaths, !paths.isEmpty else { return nil }
        return Self.searchTextForFilePaths(paths).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// OCR text for image items; ignores file path tokens for fileURL images.
    var ocrTextForImage: String? {
        guard itemType == .image || isFileURLImage, let sourceText = completeSearchText else { return nil }
        if let cachedImageOCRText { return cachedImageOCRText.value }

        let result = Self.imageOCRText(from: sourceText, stripping: imageOCRFilePrefix ?? "")
        // Deferred file paths can still change, and large results need not retain a second copy.
        if (result?.utf8.count ?? 0) <= 16_384,
           pasteboardType != .fileURL || cachedFilePaths?.isEmpty == false {
            cachedImageOCRText = ImageOCRText(value: result)
        }
        return result
    }

    nonisolated static func imageOCRText(from sourceText: String, stripping filePrefix: String) -> String? {
        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if !filePrefix.isEmpty {
            if trimmed == filePrefix { return nil }
            if trimmed.hasPrefix(filePrefix) {
                let remainder = trimmed.dropFirst(filePrefix.count)
                let cleaned = String(remainder).trimmingCharacters(in: .whitespacesAndNewlines)
                return cleaned.isEmpty ? nil : cleaned
            }
        }

        return trimmed
    }

    nonisolated static func searchTextForFilePaths(_ paths: [String]) -> String {
        let cleanedPaths = paths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleanedPaths.isEmpty else { return "" }

        var tokens: [String] = []
        var seen = Set<String>()

        for rawPath in cleanedPaths {
            if seen.insert(rawPath).inserted {
                tokens.append(rawPath)
            }
            let normalizedPath = Self.normalizeFilePath(rawPath)
            let fileName = (normalizedPath as NSString).lastPathComponent
            if !fileName.isEmpty, seen.insert(fileName).inserted {
                tokens.append(fileName)
            }
        }

        return tokens.joined(separator: "\n")
    }
}
