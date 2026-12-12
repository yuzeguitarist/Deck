// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import UniformTypeIdentifiers

/// Builds native AppKit `NSDraggingItem`s for recycled horizontal cards and vertical rows,
/// matching `ClipboardItem+Drag` (real image bytes + file URL for images, all existing URLs
/// for multi-file items, and rich/plain representations for text/URL/color items).
@MainActor
enum ClipItemNativeDragHelper {
    static func makeDraggingItems(for item: ClipboardItem, frame: NSRect) -> [NSDraggingItem] {
        switch item.itemType {
        case .image:
            return makeImageDraggingItems(for: item, frame: frame)
        case .file:
            return makeFileDraggingItems(for: item, frame: frame)
        case .text, .code, .color, .richText, .url:
            guard let content = item.completeSearchText else { return [] }
            let text = content.isEmpty ? item.displayDescription() : content
            let writer = NSPasteboardItem()
            if item.itemType == .richText, let data = item.resolvedData() {
                writer.setData(data, forType: item.pasteboardType)
            }
            if item.itemType == .url { writer.setString(text, forType: .URL) }
            writer.setString(text, forType: .string)
            // Finder and file-only targets need the same smart export as the SwiftUI cards.
            if !content.isEmpty, let file = item.makeTextFile() {
                writer.setString(file.absoluteString, forType: .fileURL)
            }
            return [wrap(writer, frame: frame)]
        }
    }

    private static func makeImageDraggingItems(for item: ClipboardItem, frame: NSRect) -> [NSDraggingItem] {
        if item.pasteboardType == .fileURL, (item.filePaths?.count ?? 0) > 1 {
            return makeFileDraggingItems(for: item, frame: frame)
        }
        let writer = NSPasteboardItem()
        let file = item.makeImageFile()
        if item.pasteboardType == .fileURL, file == nil { return [] }
        if let file { writer.setString(file.absoluteString, forType: .fileURL) }
        let bytes = item.resolvedData()
        if let bytes, !bytes.isEmpty {
            let type = resolvedImagePasteboardType(data: bytes, fileURL: file, fallback: item.imagePasteboardType)
            writer.setData(bytes, forType: type)
        }
        guard !writer.types.isEmpty else { return [] }
        return [wrap(writer, frame: frame)]
    }

    private static func makeFileDraggingItems(for item: ClipboardItem, frame: NSRect) -> [NSDraggingItem] {
        let urls = item.filesForPaste()
        guard !urls.isEmpty else { return [] }
        return urls.map { wrap($0 as NSURL, frame: frame) }
    }

    private static func wrap(_ writer: any NSPasteboardWriting, frame: NSRect) -> NSDraggingItem {
        let draggingItem = NSDraggingItem(pasteboardWriter: writer)
        draggingItem.setDraggingFrame(frame, contents: nil)
        return draggingItem
    }

    private static func resolvedImagePasteboardType(
        data: Data,
        fileURL: URL?,
        fallback: NSPasteboard.PasteboardType
    ) -> NSPasteboard.PasteboardType {
        if isPNGBytes(data) {
            return .png
        }
        if let ext = fileURL?.pathExtension, !ext.isEmpty,
           let utType = UTType(filenameExtension: ext), utType.conforms(to: .image) {
            return NSPasteboard.PasteboardType(utType.identifier)
        }
        return fallback
    }

    private static func isPNGBytes(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        return data.withUnsafeBytes { buf in
            let b = buf.bindMemory(to: UInt8.self)
            return b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47
        }
    }
}
