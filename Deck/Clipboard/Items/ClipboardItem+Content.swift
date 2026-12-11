// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuickLookThumbnailing

extension ClipboardItem {
    func parsedPayloadForTransfer() -> ParsedPayload {
        ParsedPayload(
            pasteboardTypeRaw: pasteboardType.rawValue,
            data: data,
            previewData: resolvedPreviewData(),
            timestamp: timestamp,
            appPath: appPath,
            appName: appName,
            searchText: searchText,
            contentLength: contentLength,
            itemType: itemType
        )
    }

    var data: Data {
        storedPayloadData()
    }

    private func storedPayloadData() -> Data {
        if inlineDataIsSearchText {
            return Data(searchText.utf8)
        }
        return inlineData
    }

    /// Keep plain-text payloads that are exactly the search text UTF-8 as one string.
    func adoptPayloadData(_ data: Data) {
        let count = data.count
        var text = count > 0 ? searchText : ""
        let sharesSearchText = count > 0 && text.utf8.count == count && text.withUTF8 { textBytes in
            data.withUnsafeBytes { payloadBytes in
                // Both buffers have the same nonzero length.
                memcmp(textBytes.baseAddress!, payloadBytes.baseAddress!, count) == 0
            }
        }
        if sharesSearchText {
            inlineData = Data()
            inlineDataIsSearchText = true
        } else {
            inlineData = data
            inlineDataIsSearchText = false
        }
    }

    var hasFullData: Bool {
        dataIsFull
    }

    func setDeferredDataLoader(_ loader: @escaping () -> Data?) {
        fullDataLoader = loader
    }

    func setHistoryImageDataLoader(_ loader: @escaping () async -> Data?) {
        historyImageDataLoader = loader
    }

    func setDeferredPreviewDataLoaders(
        asyncLoader: @escaping () async -> Data?,
        syncLoader: @escaping () -> Data?
    ) {
        previewDataLoader = asyncLoader
        syncPreviewDataLoader = syncLoader
    }

    var hasRepresentationData: Bool {
        inlineRepresentationData != nil
            || representationDataLoader != nil
            || (mainFlags.contains(.hasDeferredRepresentations) && storageBinding?.host != nil && id != nil)
    }

    func setDeferredRepresentationDataLoader(_ loader: @escaping () -> Data?) {
        representationDataLoader = loader
    }

    func resolvedRepresentationData() -> Data? {
        if let inline = inlineRepresentationData { return inline }
        if let loader = representationDataLoader { return loader() }
        if mainFlags.contains(.hasDeferredRepresentations),
           let host = storageBinding?.host, let itemId = id {
            return host.fetchRepresentations(for: itemId)
        }
        return nil
    }

    /// Load and cache full data when needed (for non-blob items).
    func loadFullData() -> Data? {
        if dataIsFull {
            return storedPayloadData()
        }

        dataLock.lock()
        defer { dataLock.unlock() }

        if dataIsFull {
            return storedPayloadData()
        }

        if let loaded = fullDataLoader?() {
            adoptPayloadData(loaded)
            dataIsFull = true
            return loaded
        }
        if mainFlags.contains(.hasDeferredFullData),
           let host = storageBinding?.host, let itemId = id,
           let loaded = host.fetchData(for: itemId, isEncrypted: storedRowEncrypted) {
            adoptPayloadData(loaded)
            dataIsFull = true
            return loaded
        }

        return storedPayloadData()
    }

    /// Loads the full data: reads the external file first if there is one (decrypting automatically), otherwise returns the in-memory data
    func resolvedData() -> Data? {
        if let blobPath, FileManager.default.fileExists(atPath: blobPath) {
            // BlobStorage.load() handles decryption automatically
            return BlobStorage.shared.load(path: blobPath)
        }
        if itemType == .image, pasteboardType == .fileURL, let path = primaryFilePath {
            let fileURL = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return loadFullData() }
            if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
               let fileSize = attrs[.size] as? NSNumber,
               fileSize.intValue > Self.maxImageDataSize {
                return nil
            }
            return try? Data(contentsOf: fileURL, options: [.mappedIfSafe])
        }
        return loadFullData()
    }

    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "bmp", "tiff", "tif", "heic", "heif", "webp", "ico", "icns", "raw", "cr2", "nef", "arw"
    ]

    private static let pdfExtensions: Set<String> = ["pdf"]
    private static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]
    private static let officeExtensions: Set<String> = [
        "doc", "docx", "docm", "dot", "dotx",
        "xls", "xlsx", "xlsm", "xlt", "xltx",
        "ppt", "pptx", "pptm", "pot", "potx", "pps", "ppsx"
    ]

    var isPDF: Bool {
        guard itemType == .file, let rawPath = filePaths?.first else { return false }
        let firstPath = Self.normalizeFilePath(rawPath)
        let ext = (firstPath as NSString).pathExtension.lowercased()
        return Self.pdfExtensions.contains(ext)
    }

    var isFileURLImage: Bool {
        guard pasteboardType == .fileURL, let paths = filePaths, !paths.isEmpty else { return false }
        return paths.allSatisfy { path in
            let resolvedPath = Self.normalizeFilePath(path)
            let ext = (resolvedPath as NSString).pathExtension.lowercased()
            if Self.imageExtensions.contains(ext) { return true }
            if !ext.isEmpty, let type = UTType(filenameExtension: ext), type.conforms(to: .image) {
                return true
            }
            return false
        }
    }

    var firstPDFPath: String? {
        guard isPDF, let rawPath = filePaths?.first else { return nil }
        return Self.normalizeFilePath(rawPath)
    }

    var isMarkdownFile: Bool {
        guard itemType == .file, let rawPath = filePaths?.first else { return false }
        let firstPath = Self.normalizeFilePath(rawPath)
        let ext = (firstPath as NSString).pathExtension.lowercased()
        return Self.markdownExtensions.contains(ext)
    }

    var firstMarkdownPath: String? {
        guard isMarkdownFile, let rawPath = filePaths?.first else { return nil }
        return Self.normalizeFilePath(rawPath)
    }

    /// Checks if the item is a single Office document that can use QuickLook.
    var officePreviewPath: String? {
        guard itemType == .file, let paths = filePaths, paths.count == 1, let rawPath = paths.first else {
            return nil
        }
        let firstPath = Self.normalizeFilePath(rawPath)
        let ext = (firstPath as NSString).pathExtension.lowercased()
        guard Self.officeExtensions.contains(ext) else { return nil }
        guard FileManager.default.fileExists(atPath: firstPath) else { return nil }
        return firstPath
    }
    
    func detectItemType() -> ClipItemType {
        Self.detectItemType(
            pasteboardType: pasteboardType,
            searchText: searchText,
            contentLength: contentLength,
            filePaths: filePaths ?? []
        )
    }

    nonisolated static func detectItemType(
        pasteboardType: PasteboardType,
        searchText: String,
        contentLength: Int,
        filePaths: [String]
    ) -> ClipItemType {
        log.debug("detectItemType for pasteboardType: \(pasteboardType.rawValue)")

        if pasteboardType.isImage() {
            log.debug("Detected as image (\(pasteboardType.rawValue))")
            return .image
        }

        switch pasteboardType {
        case .fileURL:
            if Self.filePathsAreImages(filePaths) {
                log.debug("All files are images, returning .image")
                return .image
            }
            log.debug("Returning .file")
            return .file
        case .rtf, .rtfd, .flatRTFD:
            let rawText = searchText
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isHexColor { return .color }
            // URL detection should win over code detection (e.g. URLs inside markdown/rtf).
            if trimmed.asCompleteURL() != nil { return .url }
            let sample: String
            let maxAnalysisLength = 8_000
            if contentLength > maxAnalysisLength,
               let end = rawText.index(rawText.startIndex, offsetBy: maxAnalysisLength, limitedBy: rawText.endIndex) {
                sample = String(rawText[..<end])
            } else {
                sample = rawText
            }
            if let language = SmartTextService.shared.detectCodeLanguage(in: sample), language != .markdown { return .code }
            if sample.isCodeSnippet { return .code }
            return .richText
        case .string:
            let rawText = searchText
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isHexColor { return .color }
            if trimmed.asCompleteURL() != nil { return .url }
            let sample: String
            let maxAnalysisLength = 8_000
            if contentLength > maxAnalysisLength,
               let end = rawText.index(rawText.startIndex, offsetBy: maxAnalysisLength, limitedBy: rawText.endIndex) {
                sample = String(rawText[..<end])
            } else {
                sample = rawText
            }
            if let language = SmartTextService.shared.detectCodeLanguage(in: sample), language != .markdown { return .code }
            if sample.isCodeSnippet { return .code }
            return .text
        default:
            return .text
        }
    }

    nonisolated private static func filePathsAreImages(_ paths: [String]) -> Bool {
        guard !paths.isEmpty else { return false }
        let knownImageExtensions: Set<String> = [
            "png", "jpg", "jpeg", "gif", "bmp", "tiff", "tif", "heic", "heif", "webp", "ico", "icns", "raw", "cr2", "nef", "arw"
        ]
        return paths.allSatisfy { path in
            let resolvedPath = Self.normalizeFilePath(path)
            let ext = (resolvedPath as NSString).pathExtension.lowercased()
            if knownImageExtensions.contains(ext) { return true }
            if !ext.isEmpty, let type = UTType(filenameExtension: ext), type.conforms(to: .image) {
                return true
            }
            return false
        }
    }
}
