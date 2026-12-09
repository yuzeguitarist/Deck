// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import DeckSync
import UniformTypeIdentifiers

// Clips of the history as all devices see them, and back.

extension Clip.Kind {
    nonisolated init?(_ itemType: String) {
        switch itemType {
        case ClipItemType.text.rawValue: self = .text
        case ClipItemType.richText.rawValue: self = .richText
        case ClipItemType.url.rawValue: self = .link
        case ClipItemType.code.rawValue: self = .code
        case ClipItemType.color.rawValue: self = .color
        case ClipItemType.image.rawValue: self = .image
        default: return nil
        }
    }

    /// Nil for what this Mac does not take from other devices.
    nonisolated var itemType: ClipItemType? {
        switch self {
        case .text: .text
        case .richText: .richText
        case .link: .url
        case .code: .code
        case .color: .color
        case .image: .image
        case .file, .other: nil
        }
    }
}

extension HistoryRecord {
    nonisolated var key: DocumentKey { DocumentKey(.clip, uniqueId) }

    /// Text found in a picture, without the path that a file has in front of it.
    nonisolated var recognized: String {
        guard isImage else { return "" }
        guard isFile else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let path = ClipboardItem.searchTextForFilePaths(Array(lines.prefix(1))).trimmingCharacters(in: .whitespacesAndNewlines)
        return ClipboardItem.imageOCRText(from: text, stripping: path) ?? ""
    }
}

extension Clip {
    /// Nil when other devices cannot use it.
    nonisolated init?(_ record: HistoryRecord, tag: String?, device: String, source: HistoryBlobSource) async throws {
        guard record.canLeave, let kind = Kind(record.itemType) else { return nil }
        let app = record.appName.isEmpty ? nil : App(name: record.appName, bundleID: Bundle(path: record.appPath)?.bundleIdentifier ?? "")
        let content: Content
        if kind == .image {
            guard let image = try await source.content(of: record), image.payload.data.count <= HistoryBlobSource.sizeLimit,
                  let thumbnail = ClipThumbnail(of: image.payload.data) else { return nil }
            content = Content(
                kind: kind, type: image.type, text: "", thumbnail: thumbnail.data, width: thumbnail.width, height: thumbnail.height,
                length: image.payload.data.count, blob: Blob(size: image.payload.data.count, name: image.fileName), app: app, device: device)
        } else {
            let text = ClipText(record.text)
            let isPlain = record.type == PasteboardType.string.rawValue
            var blob: Blob?
            if record.hasArchive || !isPlain || !text.isWhole {
                guard let size = try await source.content(of: record)?.payload.blob.count else { return nil }
                if size <= HistoryBlobSource.sizeLimit { blob = Blob(size: size) }
            }
            guard blob != nil || (isPlain && text.isWhole && !record.text.isEmpty) else { return nil }
            content = Content(
                kind: kind, type: record.type, text: text.inline, length: record.length, blob: blob, app: app, device: device)
        }
        self.init(
            id: record.uniqueId, content: content, title: record.title, tag: tag,
            used: Date(timeIntervalSince1970: TimeInterval(record.timestamp)), recognized: record.recognized)
    }

    private nonisolated var pasteboardType: PasteboardType { PasteboardType(content.type) }

    private nonisolated var isRich: Bool { [.rtf, .rtfd, .flatRTFD].contains(pasteboardType) }

    /// Whether the history can keep the clip at all.
    nonisolated var isKnownKind: Bool {
        content.kind.itemType != nil && (content.kind != .image || (pasteboardType.isImage() && content.blob != nil))
    }

    /// Whether the clip is nothing without its data.
    nonisolated var needsBlob: Bool {
        content.blob != nil && (content.kind == .image || isRich || !content.isWhole)
    }

    /// The clip as the history keeps it.
    @MainActor func item(payload: ClipPayload?, tagId: Int) -> ClipboardItem? {
        guard let itemType = content.kind.itemType else { return nil }
        let type: PasteboardType
        let data: Data
        let text: String
        if content.kind == .image {
            guard let payload, !payload.data.isEmpty else { return nil }
            (type, data, text) = (pasteboardType, payload.data, recognized)
        } else if isRich {
            guard let payload, !payload.data.isEmpty else { return nil }
            (type, data) = (pasteboardType, payload.data)
            guard let whole = content.isWhole ? content.text : NSAttributedString(with: data, type: type)?.string else { return nil }
            text = whole
        } else {
            type = .string
            let isText = UTType(content.type)?.conforms(to: .text) ?? false
            if isText, let payload, !payload.data.isEmpty {
                (data, text) = (payload.data, String(decoding: payload.data, as: UTF8.self))
            } else {
                guard content.isWhole, !content.text.isEmpty else { return nil }
                (data, text) = (Data(content.text.utf8), content.text)
            }
        }
        let path = content.app.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) }?.path
        return ClipboardItem(
            pasteboardType: type, data: data, previewData: type == .string ? Data(text.prefix(250).utf8) : nil,
            timestamp: Int64(used.timeIntervalSince1970), appPath: path ?? "", appName: content.app?.name ?? "", customTitle: title,
            searchText: text, contentLength: content.kind == .image ? data.count : (text as NSString).length, tagId: tagId,
            uniqueId: id, itemType: itemType,
            representationData: payload?.archive.flatMap { ClipboardRepresentations.decode($0) == nil ? nil : $0 })
    }
}
