// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import UniformTypeIdentifiers

enum FilePreviewRules {
    nonisolated static let pdfExtensions: Set<String> = ["pdf"]
    nonisolated static let markdownExtensions = Set(SmartTextService.CodeLanguage.markdown.fileExtensions)
    nonisolated static let officeExtensions: Set<String> = [
        "doc", "docx", "docm", "dot", "dotx",
        "xls", "xlsx", "xlsm", "xlt", "xltx",
        "ppt", "pptx", "pptm", "pot", "potx", "pps", "ppsx"
    ]
    nonisolated static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "bmp", "tiff", "tif", "heic", "heif", "webp", "ico", "icns", "raw", "cr2", "nef", "arw"
    ]

    nonisolated static func resolvedPath(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.hasPrefix("file://"), let url = URL(string: trimmed) {
            return url.path
        }
        return trimmed
    }

    nonisolated static func fileExtension(for path: String) -> String {
        URL(fileURLWithPath: path).pathExtension.lowercased()
    }

    nonisolated static func requiresExtendedHeight(for rawPath: String) -> Bool {
        let path = resolvedPath(rawPath)
        guard !path.isEmpty else { return false }
        let ext = fileExtension(for: path)
        if pdfExtensions.contains(ext) || markdownExtensions.contains(ext) || officeExtensions.contains(ext) {
            return true
        }
        return false
    }

    nonisolated static func requiresMediaHeight(for rawPath: String) -> Bool {
        let path = resolvedPath(rawPath)
        guard !path.isEmpty else { return false }
        return isImage(path) || isMovie(path)
    }

    nonisolated static func isPDF(_ path: String) -> Bool {
        pdfExtensions.contains(fileExtension(for: path))
    }

    nonisolated static func isMarkdown(_ path: String) -> Bool {
        markdownExtensions.contains(fileExtension(for: path))
    }

    nonisolated static func isImage(_ path: String) -> Bool {
        let ext = fileExtension(for: path)
        if imageExtensions.contains(ext) {
            return true
        }
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .image)
    }

    nonisolated static func isMovie(_ path: String) -> Bool {
        UTType(filenameExtension: fileExtension(for: path))?.conforms(to: .movie) == true
    }

    /// Whether the text in a file of this kind describes something to look at, such as a page, a table or a
    /// solid, which Quick Look draws.
    nonisolated static func isDrawnFromText(_ path: String) -> Bool {
        guard let type = UTType(filenameExtension: fileExtension(for: path)) else { return false }
        return [.html, .rtf, .delimitedText, .contact, .calendarEvent, .emailMessage, .threeDContent, .compositeContent].contains(where: type.conforms)
    }
}
