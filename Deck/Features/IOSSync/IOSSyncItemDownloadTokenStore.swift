// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import UniformTypeIdentifiers

struct IOSSyncItemDownloadTokenRecord: Sendable {
    let itemId: Int64
    let expiresAt: Date
    var consumed: Bool
}

/// Thread-safe single-use download token; used by HTTP routes outside the MainActor.
final class IOSSyncItemDownloadTokenStore: @unchecked Sendable {
    static let shared = IOSSyncItemDownloadTokenStore()

    private let lock = NSLock()
    private var entries: [String: IOSSyncItemDownloadTokenRecord] = [:]

    private init() {}

    func mintToken(itemId: Int64, ttlSeconds: TimeInterval = 60) -> String {
        lock.lock()
        defer { lock.unlock() }
        pruneLocked()
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        entries[token] = IOSSyncItemDownloadTokenRecord(
            itemId: itemId,
            expiresAt: Date().addingTimeInterval(ttlSeconds),
            consumed: false
        )
        return token
    }

    /// Validates and consumes the token once; returns `nil` on failure (expired, unknown, already used).
    func consumeToken(_ token: String) -> Int64? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        pruneLocked()
        guard var rec = entries[trimmed] else { return nil }
        guard !rec.consumed, Date() < rec.expiresAt else { return nil }
        rec.consumed = true
        entries[trimmed] = rec
        return rec.itemId
    }

    private func pruneLocked() {
        let now = Date()
        entries = entries.filter { _, v in
            !v.consumed && now < v.expiresAt
        }
    }
}

func iosSyncDefaultFileName(contentType: String?, declaredKind: String?) -> String {
    let kind = declaredKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if kind == "image" {
        if let ext = iosSyncExtension(forMime: contentType), !ext.isEmpty {
            return "image.\(ext)"
        }
        return "image.png"
    }
    if let ext = iosSyncExtension(forMime: contentType), !ext.isEmpty {
        return "attachment.\(ext)"
    }
    return "attachment.bin"
}

func iosSyncMimeTypeForDownload(fileName: String, item: ClipboardItem) -> String {
    let name = fileName
    let ext = (name as NSString).pathExtension.lowercased()
    if !ext.isEmpty, let t = UTType(filenameExtension: ext), let mime = t.preferredMIMEType {
        return mime
    }
    if item.itemType == .image {
        if item.pasteboardType.isImage() {
            if let ut = UTType(item.pasteboardType.rawValue), let m = ut.preferredMIMEType { return m }
        }
        return "image/png"
    }
    return "application/octet-stream"
}

/// Builds bytes, download file name and MIME for `item/download` (only for items already approved for download).
func iosSyncExportPayloadForDownload(item: ClipboardItem) -> (data: Data, fileName: String, mime: String)? {
    if item.pasteboardType == .fileURL {
        let paths = item.normalizedFilePaths
        guard paths.count == 1 else { return nil }
        let path = paths[0]
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: [.mappedIfSafe]), !data.isEmpty else { return nil }
        let fileName = (path as NSString).lastPathComponent
        let mime = iosSyncMimeTypeForDownload(fileName: fileName, item: item)
        return (data, LANFileArchiver.safeFileName(fileName, defaultName: "attachment.bin"), mime)
    }
    if item.itemType == .image {
        guard let data = item.resolvedData(), !data.isEmpty else { return nil }
        let fileName: String = {
            if item.pasteboardType.isImage(),
               let ut = UTType(item.pasteboardType.rawValue),
               let ext = ut.preferredFilenameExtension {
                return "image.\(ext)"
            }
            return "image.png"
        }()
        let mime = iosSyncMimeTypeForDownload(fileName: fileName, item: item)
        return (data, LANFileArchiver.safeFileName(fileName, defaultName: "image.png"), mime)
    }
    return nil
}

func iosSyncRFC5987DispositionFileName(_ name: String) -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    // Must match the non-empty branch below: the whole string is a Content-Disposition header, not just a bare file name.
    let effective = trimmed.isEmpty ? "attachment.bin" : trimmed
    let ascii = effective.unicodeScalars.map { s -> Character in
        if s.value < 128, !"\\\";".unicodeScalars.contains(s) {
            return Character(s)
        }
        return "_"
    }
    let fallback = String(ascii)
    let enc = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
    let pct = effective.addingPercentEncoding(withAllowedCharacters: enc) ?? effective
    return "attachment; filename=\"\(fallback)\"; filename*=UTF-8''\(pct)"
}
