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
        case .richText:
            let pbItem = NSPasteboardItem()
            let richData = item.resolvedData() ?? (item.data.isEmpty ? nil : item.data)
            if let richData {
                pbItem.setData(richData, forType: item.pasteboardType)
            }
            if !item.searchText.isEmpty {
                pbItem.setString(item.searchText, forType: .string)
            } else if richData == nil {
                pbItem.setString(item.displayDescription(), forType: .string)
            }
            return [wrap(pbItem, frame: frame)]
        case .url:
            let text = !item.searchText.isEmpty ? item.searchText : item.displayDescription()
            let pbItem = NSPasteboardItem()
            pbItem.setString(text, forType: .URL)
            pbItem.setString(text, forType: .string)
            return [wrap(pbItem, frame: frame)]
        case .text, .code, .color:
            let text = !item.searchText.isEmpty ? item.searchText : item.displayDescription()
            let pbItem = NSPasteboardItem()
            pbItem.setString(text, forType: .string)
            return [wrap(pbItem, frame: frame)]
        }
    }

    private static func makeImageDraggingItems(for item: ClipboardItem, frame: NSRect) -> [NSDraggingItem] {
        let urls = item.filesForPaste()
        if urls.count > 1 {
            return urls.map { wrap($0 as NSURL, frame: frame) }
        }

        let pbItem = NSPasteboardItem()
        var wroteAny = false

        if let url = urls.first {
            pbItem.setString(url.absoluteString, forType: .fileURL)
            wroteAny = true
        }

        let imageData: Data? = item.resolvedData()
            ?? (item.data.isEmpty ? nil : item.data)
            ?? urls.first.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }

        if let imageData, !imageData.isEmpty {
            let preferredType = resolvedImagePasteboardType(data: imageData, fileURL: urls.first, fallback: item.imagePasteboardType)
            pbItem.setData(imageData, forType: preferredType)
            if preferredType != .png && isPNGBytes(imageData) {
                pbItem.setData(imageData, forType: .png)
            }
            wroteAny = true
        }

        guard wroteAny else { return [] }
        return [wrap(pbItem, frame: frame)]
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
