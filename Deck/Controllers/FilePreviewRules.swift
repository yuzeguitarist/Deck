// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import PDFKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

enum FilePreviewRules {
    nonisolated static let pdfExtensions: Set<String> = ["pdf"]
    nonisolated static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]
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
        return isImage(path)
    }

    nonisolated static func isPDF(_ path: String) -> Bool {
        pdfExtensions.contains(fileExtension(for: path))
    }

    nonisolated static func isMarkdown(_ path: String) -> Bool {
        markdownExtensions.contains(fileExtension(for: path))
    }

    nonisolated static func isOffice(_ path: String) -> Bool {
        let ext = fileExtension(for: path)
        guard officeExtensions.contains(ext) else { return false }
        return FileManager.default.fileExists(atPath: path)
    }

    nonisolated static func isImage(_ path: String) -> Bool {
        let ext = fileExtension(for: path)
        if imageExtensions.contains(ext) {
            return true
        }
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .image)
    }
}
