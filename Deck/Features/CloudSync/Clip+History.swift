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
        case ClipItemType.file.rawValue: self = .file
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
        case .file: .file
        case .other: nil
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
        let origin = SyncSource(name: record.appName, path: record.appPath)
        let app = origin.name.isEmpty || origin.isDeviceLabel ? nil : App(name: origin.name, bundleID: Bundle(path: origin.path)?.bundleIdentifier ?? "")
        let content: Content
        switch kind {
        case .image:
            guard let image = try await source.content(of: record),
                  let measured = try? image.original.measureAndDigest(maxSize: CloudBlobs.sizeLimit),
                  let thumbnail = ClipThumbnail(of: image.original) else { return nil }
            content = Content(
                kind: kind, type: image.type, text: "", thumbnail: thumbnail.data, width: thumbnail.width, height: thumbnail.height,
                length: measured.size, blob: Blob(size: measured.size, name: image.fileName, digest: measured.digest), app: app, device: device)
        case .file:
            guard let file = try await source.content(of: record),
                  let measured = try? file.original.measureAndDigest(maxSize: CloudBlobs.sizeLimit),
                  let name = file.fileName else { return nil }
            content = Content(
                kind: kind, type: file.type, text: name, length: measured.size,
                blob: Blob(size: measured.size, name: name, digest: measured.digest), app: app, device: device)
        default:
            let text = ClipText(record.text)
            let isPlain = record.type == PasteboardType.string.rawValue
            var blob: Blob?
            if record.hasArchive || !isPlain || !text.isWhole {
                guard let original = try await source.content(of: record)?.original else { return nil }
                let measured: (size: Int, digest: Data)?
                do { measured = try original.measureAndDigest(maxSize: CloudBlobs.sizeLimit) } catch { return nil }
                if let measured { blob = Blob(size: measured.size, digest: measured.digest) }
            }
            guard blob != nil || (isPlain && text.isWhole && !record.text.isEmpty) else { return nil }
            // Older rows of copied plain text have the length in bytes. Text without an original is all here.
            let length = blob == nil ? min(record.length, text.inline.utf16.count) : record.length
            content = Content(
                kind: kind, type: record.type, text: text.inline, length: length, blob: blob, app: app, device: device)
        }
        self.init(
            id: record.uniqueId, content: content, title: record.title, tag: tag,
            used: Date(timeIntervalSince1970: TimeInterval(record.timestamp)), recognized: record.recognized)
    }

    /// Pictures larger than this come to this Mac as picture files, and texts larger than this not at all: the
    /// history holds their data in memory.
    nonisolated static let largestHeldBlob = 256 * 1024 * 1024

    /// Whether the history keeps the clip as the path of a file among the received files.
    nonisolated var isKeptAsFile: Bool {
        content.kind == .file || content.kind == .image && (content.blob?.size ?? 0) > Self.largestHeldBlob
    }

    /// Whether this Mac can take the data of the clip.
    nonisolated var canTakeBlob: Bool {
        content.blob.map { $0.parts > 0 && $0.size <= (isKeptAsFile ? CloudBlobs.sizeLimit : Self.largestHeldBlob) } ?? false
    }

    private nonisolated var pasteboardType: PasteboardType { PasteboardType(content.type) }

    private nonisolated var isRich: Bool { [.rtf, .rtfd, .flatRTFD].contains(pasteboardType) }

    /// Whether the history can keep the clip at all.
    nonisolated var isKnownKind: Bool {
        switch content.kind {
        case .image: pasteboardType.isImage() && canTakeBlob
        case .file: canTakeBlob
        case .other: false
        default: !needsBlob || canTakeBlob
        }
    }

    /// Whether the clip is nothing without its data.
    nonisolated var needsBlob: Bool {
        content.blob != nil && (content.kind == .image || content.kind == .file || isRich || !content.isWhole)
    }

    /// A device label fills in for a missing source app, regardless of how the clip arrived.
    @MainActor func historySource(_ device: SyncSource.Device?) -> SyncSource? {
        if let app = content.app {
            let path = app.bundleID.isEmpty ? nil : NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID)?.path
            if !app.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return SyncSource(name: app.name, path: path ?? "")
            }
            if let path { return SyncSource(name: FileManager.default.displayName(atPath: path), path: path) }
        }
        return device.map { SyncSource(name: $0.rawValue, path: SyncSource.devicePath) }
    }

    /// The clip as the history keeps it.
    /// - Parameter file: Where its file is among the received files, when the history keeps it as one.
    @MainActor func item(payload: ClipPayload?, file: URL?, tagId: Int, device: SyncSource.Device?) -> ClipboardItem? {
        guard let itemType = content.kind.itemType else { return nil }
        let type: PasteboardType
        let data: Data
        let text: String
        if isKeptAsFile {
            guard let file else { return nil }
            type = .fileURL
            data = Data(file.path.utf8)
            let paths = ClipboardItem.searchTextForFilePaths([file.path])
            text = content.kind == .image && !recognized.isEmpty ? paths + "\n" + recognized : paths
        } else if content.kind == .image {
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
        let source = historySource(device)
        return ClipboardItem(
            pasteboardType: type, data: data, previewData: type == .string ? Data(text.prefix(250).utf8) : nil,
            timestamp: Int64(used.timeIntervalSince1970), appPath: source?.path ?? "", appName: source?.name ?? "", customTitle: title,
            searchText: text, contentLength: content.kind == .image || type == .fileURL ? data.count : (text as NSString).length, tagId: tagId,
            uniqueId: id, itemType: itemType,
            representationData: payload?.archive.flatMap { ClipboardRepresentations.decode($0) == nil ? nil : $0 })
    }
}
