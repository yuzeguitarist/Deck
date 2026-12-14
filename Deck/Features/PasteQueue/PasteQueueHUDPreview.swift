// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation

/// Zero-network, zero-disk-blocking row preview formatting for the Paste Stack HUD.
///
/// Always reads `ClipboardItem.listText` rather than `searchText` so deferred long texts
/// never trigger synchronous SQLite reads during 120Hz HUD rendering.
enum PasteQueueHUDPreview {
    static let maxTooltipCharacters = 300
    static let maxCodeTooltipLines = 6
    static let maxFileTooltipLines = 5

    static func primaryText(for item: ClipboardItem, imageDimensions: CGSize?) -> String {
        if item.isUnsupported || item.isFigmaClipboard {
            if let title = item.displayTitle { return title }
            return item.appName.isEmpty ? "Figma" : item.appName
        }

        switch item.itemType {
        case .image:
            return imageLabel(dimensions: imageDimensions)

        case .file:
            return fileDisplayText(for: item)

        case .color:
            return colorHexText(for: item)

        case .url:
            if let title = item.displayTitle { return title }
            return strippedURLDisplay(item.listText)

        case .code:
            if let title = item.displayTitle { return title }
            return firstNonEmptyCodeLine(item.listText)

        case .text, .richText:
            if let title = item.displayTitle { return title }
            return collapsedSingleLineText(item.listText)
        }
    }

    static func tooltipText(for item: ClipboardItem, imageDimensions: CGSize?) -> String {
        if item.isUnsupported || item.isFigmaClipboard {
            let app = item.appName.isEmpty ? "Figma" : item.appName
            if let title = item.displayTitle { return "\(title) · \(app)" }
            return app
        }

        switch item.itemType {
        case .image:
            var parts = [imageLabel(dimensions: imageDimensions)]
            let format = imageFormatLabel(for: item)
            if !format.isEmpty { parts.append(format) }
            if !item.appName.isEmpty { parts.append(item.appName) }
            return parts.joined(separator: " · ")

        case .file:
            let paths = item.normalizedFilePaths
            guard !paths.isEmpty else { return NSLocalizedString("文件", comment: "File") }
            let names = paths.prefix(maxFileTooltipLines).map { ($0 as NSString).lastPathComponent }
            if paths.count > maxFileTooltipLines {
                return (names + ["+\(paths.count - maxFileTooltipLines)"]).joined(separator: "\n")
            }
            return names.joined(separator: "\n")

        case .color:
            let hex = colorHexText(for: item)
            guard let color = item.colorValue?.usingColorSpace(.sRGB) else { return hex }
            let r = Int((color.redComponent * 255).rounded())
            let g = Int((color.greenComponent * 255).rounded())
            let b = Int((color.blueComponent * 255).rounded())
            return "\(hex) · rgb(\(r), \(g), \(b))"

        case .url:
            let raw = item.listText.trimmingCharacters(in: .whitespacesAndNewlines)
            return truncatedTooltip(raw)

        case .code:
            let lines = item.listText
                .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .prefix(maxCodeTooltipLines)
                .map(String.init)
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return truncatedTooltip(lines)

        case .text, .richText:
            let trimmed = item.listText.trimmingCharacters(in: .whitespacesAndNewlines)
            return truncatedTooltip(trimmed)
        }
    }

    /// Returns whether hovering a row should reveal a peek tooltip with fuller content.
    static func shouldShowPeekTooltip(for item: ClipboardItem, primaryText: String) -> Bool {
        switch item.itemType {
        case .image, .color:
            return true
        case .file:
            return (item.normalizedFilePaths.count > 1) || primaryText.count > 24
        case .url:
            return true
        case .code, .text, .richText:
            let trimmed = item.listText.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.count > 28 || trimmed.contains("\n")
        }
    }

    static func imageLabel(dimensions: CGSize?) -> String {
        guard let dimensions, dimensions.width > 0, dimensions.height > 0 else {
            return NSLocalizedString("单张图片", comment: "HUD single image preview without dimensions")
        }
        return String.localizedStringWithFormat(
            NSLocalizedString("图片 · %lld×%lld", comment: "HUD single image preview with dimensions"),
            Int64(dimensions.width.rounded()),
            Int64(dimensions.height.rounded())
        )
    }

    static func fileDisplayText(for item: ClipboardItem) -> String {
        let paths = item.normalizedFilePaths
        guard let firstPath = paths.first else {
            return NSLocalizedString("文件", comment: "File")
        }
        let firstName = (firstPath as NSString).lastPathComponent
        let displayName = firstName.isEmpty ? firstPath : firstName
        guard paths.count > 1 else { return displayName }
        if displayName.count <= 18 {
            return "\(displayName) +\(paths.count - 1)"
        }
        return String.localizedStringWithFormat(
            NSLocalizedString("共 %lld 个文件", comment: "HUD multi-file count"),
            Int64(paths.count)
        )
    }

    static func strippedURLDisplay(_ raw: String) -> String {
        var display = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if display.lowercased().hasPrefix("https://") {
            display.removeFirst("https://".count)
        } else if display.lowercased().hasPrefix("http://") {
            display.removeFirst("http://".count)
        }
        if let lastContent = display.lastIndex(where: { $0 != "/" }) {
            display = String(display[...lastContent])
        } else if !display.isEmpty {
            display = "/"
        }
        return display.isEmpty ? raw : display
    }

    static func colorHexText(for item: ClipboardItem) -> String {
        let trimmed = item.listText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        if let color = item.colorValue?.usingColorSpace(.sRGB) {
            let r = Int((color.redComponent * 255).rounded())
            let g = Int((color.greenComponent * 255).rounded())
            let b = Int((color.blueComponent * 255).rounded())
            return String(format: "#%02X%02X%02X", r, g, b)
        }
        return "#000000"
    }

    static func collapsedSingleLineText(_ raw: String) -> String {
        let collapsed = raw
            .drop(while: \.isWhitespace)
            .prefix(400)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return collapsed.isEmpty ? NSLocalizedString("空白文本", comment: "Whitespace-only clipboard item preview") : collapsed
    }

    static func firstNonEmptyCodeLine(_ raw: String) -> String {
        let trimmedHead = raw.drop(while: \.isWhitespace)
        for line in trimmedHead.prefix(600).split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return collapsedSingleLineText(raw)
    }

    static func fileIcon(for item: ClipboardItem) -> NSImage? {
        guard let path = item.primaryFilePath, !path.isEmpty else { return nil }
        return IconCache.shared.icon(forFile: path, size: NSSize(width: 16, height: 16))
    }

    private static func imageFormatLabel(for item: ClipboardItem) -> String {
        switch item.imagePasteboardType {
        case .png: return "PNG"
        case .tiff: return "TIFF"
        case .jpeg: return "JPEG"
        case .gif: return "GIF"
        case .bmp: return "BMP"
        case .webp: return "WebP"
        case .heic: return "HEIC"
        default: return ""
        }
    }

    private static func truncatedTooltip(_ text: String) -> String {
        guard text.count > maxTooltipCharacters else { return text }
        return String(text.prefix(maxTooltipCharacters)) + "…"
    }
}
