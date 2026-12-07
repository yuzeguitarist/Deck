// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// iOS sync: binary download tokens, pairing headers, MIME / default file names (used by IOSSyncService).

import AppKit
import Foundation
import UniformTypeIdentifiers

// MARK: - Download token (item id binding, single-use, short TTL)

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

// MARK: - Pairing header

nonisolated enum IOSSyncBinaryHTTPHeaders {
    static let pairingCode = "x-deck-pairing-code"
    static let filename = "x-deck-filename"
    static let itemKind = "x-deck-item-kind"
}

nonisolated func iosSyncParsePairingCodeFromHeaders(_ headers: [String: String]) -> String? {
    guard let raw = headers[IOSSyncBinaryHTTPHeaders.pairingCode]?.trimmingCharacters(in: .whitespacesAndNewlines),
          !raw.isEmpty else { return nil }
    return raw
}

nonisolated func iosSyncAuthenticateHeaders(_ headers: [String: String]) -> Bool {
    guard let code = iosSyncParsePairingCodeFromHeaders(headers) else { return false }
    return IOSSyncPairingStore.verify(code)
}

// MARK: - Filename / MIME

func iosSyncSanitizedOriginalFileName(headerName: String?) -> String {
    let raw = headerName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let base = raw.isEmpty ? "attachment.bin" : raw
    return LANFileArchiver.safeFileName(base, defaultName: "attachment.bin")
}

func iosSyncExtension(forMime mime: String?) -> String? {
    guard let m = mime?.trimmingCharacters(in: .whitespacesAndNewlines),
          !m.isEmpty else { return nil }
    return UTType(mimeType: m)?.preferredFilenameExtension
}

/// Extensions that must stay as "file" items even when the MIME is `text/plain` (e.g. plist, source files), so they are not inserted as plain-text clips.
let iosSyncBinaryPushFileExtensionsAlwaysPreserveAsFile: Set<String> = [
    "plist", "xml", "json", "html", "htm", "swift", "csv", "yaml", "yml", "md", "rtf",
    "m", "mm", "h", "c", "cpp", "cc", "cxx", "py", "rb", "go", "rs", "php", "sql",
    "gradle", "kts", "kt", "java", "cs", "vue", "tsx", "jsx", "scss", "sass", "less"
]

/// Whether the data is clearly an image/PDF/archive etc., so binary is not inserted as UTF-8 text.
func iosSyncDataAppearsToBeBinaryBlob(_ data: Data) -> Bool {
    guard !data.isEmpty else { return false }
    if data.starts(with: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) { return true }
    if data.count >= 3, data[0] == 0xFF, data[1] == 0xD8, data[2] == 0xFF { return true }
    if data.starts(with: Data("%PDF".utf8)) { return true }
    if data.starts(with: Data("bplist00".utf8)) { return true }
    if data.count >= 2, data[0] == 0x50, data[1] == 0x4B { return true }
    if data.count >= 4 {
        let b = data[0], c = data[1], d = data[2], e = data[3]
        if b == 0x00, c == 0x00, d == 0xFE, e == 0xFF { return true }
        if b == 0xFF, c == 0xFE, d == 0x00, e == 0x00 { return true }
    }
    return false
}

/// Normalizes a raw `binary/push` body to the payload and effective MIME of the "first file part" (parsed from headers for multipart).
struct IOSSyncBinaryPushNormalized: Sendable {
    let payload: Data
    /// MIME used for plain-text promotion and the default file name (top-level, or the first file part of a multipart body).
    let mimeForHeuristic: String
    /// File name used for the extension allowlist and the saved name (`X-Deck-Filename` or the part's `filename=`).
    let filenameForExtensionGuard: String?
}

/// Parses the boundary substring from `Content-Type: multipart/form-data; boundary=...`.
func iosSyncMultipartBoundary(fromLowercasedContentType ct: String) -> String? {
    guard let r = ct.range(of: "boundary=") else { return nil }
    var s = String(ct[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    if s.hasPrefix("\""), let end = s.dropFirst().firstIndex(of: "\"") {
        s = String(s[s.index(after: s.startIndex)..<end])
    } else if let semi = s.firstIndex(of: ";") {
        s = String(s[..<semi]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return s.isEmpty ? nil : s
}

private struct IOSSyncMultipartPartExtract: Sendable {
    let headerText: String
    let body: Data
}

/// Picks the first multipart part that has `filename=`; otherwise the first part with a non-empty body.
private func iosSyncExtractRelevantMultipartPart(body: Data, boundary: String) -> IOSSyncMultipartPartExtract? {
    let delim = Data(("--" + boundary).utf8)
    var searchStart = body.startIndex
    var firstNonEmpty: IOSSyncMultipartPartExtract?
    while let found = body.range(of: delim, in: searchStart..<body.endIndex) {
        var pos = found.upperBound
        if pos + 1 < body.endIndex, body[pos] == 13, body[pos + 1] == 10 { pos += 2 }
        else if pos < body.endIndex, body[pos] == 10 { pos += 1 }
        guard pos < body.endIndex else { break }
        guard let hdrEndRange = body.range(of: Data([13, 10, 13, 10]), in: pos..<body.endIndex) else { break }
        let headerData = body.subdata(in: pos..<hdrEndRange.lowerBound)
        let headerStr = String(data: headerData, encoding: .utf8) ?? ""
        let bodyStart = hdrEndRange.upperBound
        let boundarySuffix = Data(("\r\n--" + boundary).utf8)
        let partEndIdx: Data.Index
        if let nextB = body.range(of: boundarySuffix, in: bodyStart..<body.endIndex) {
            partEndIdx = nextB.lowerBound
        } else if let closing = body.range(of: Data(("--" + boundary + "--").utf8), in: bodyStart..<body.endIndex) {
            partEndIdx = closing.lowerBound
        } else {
            partEndIdx = body.endIndex
        }
        let partBody = body.subdata(in: bodyStart..<partEndIdx)
        var cleanBody = partBody
        while let last = cleanBody.last, last == 10 || last == 13 {
            cleanBody.removeLast()
        }
        let lowerHdr = headerStr.lowercased()
        let hasFilename = lowerHdr.contains("content-disposition:") && lowerHdr.contains("filename=")
        if hasFilename, !cleanBody.isEmpty {
            return IOSSyncMultipartPartExtract(headerText: headerStr, body: cleanBody)
        }
        if firstNonEmpty == nil, !cleanBody.isEmpty {
            firstNonEmpty = IOSSyncMultipartPartExtract(headerText: headerStr, body: cleanBody)
        }
        searchStart = partEndIdx
        if searchStart >= body.endIndex { break }
    }
    return firstNonEmpty
}

private func iosSyncParsePartContentTypeAndFilename(headerText: String) -> (mime: String?, filename: String?) {
    var mime: String?
    var filename: String?
    for lineSub in headerText.split(whereSeparator: \.isNewline) {
        let line = String(lineSub).trimmingCharacters(in: .whitespacesAndNewlines)
        let low = line.lowercased()
        if low.hasPrefix("content-type:") {
            let rest = String(line.dropFirst("content-type:".count)).trimmingCharacters(in: .whitespaces)
            mime = rest.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init)
        }
        if low.contains("content-disposition:"), low.contains("filename=") {
            if let r = line.range(of: "filename=", options: .caseInsensitive) {
                var raw = String(line[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.hasPrefix("\""), let end = raw.dropFirst().firstIndex(of: "\"") {
                    raw = String(raw[raw.index(after: raw.startIndex)..<end])
                } else if let semi = raw.firstIndex(of: ";") {
                    raw = String(raw[..<semi])
                }
                filename = raw.isEmpty ? nil : raw
            }
        }
    }
    return (mime, filename)
}

func iosSyncNormalizeBinaryPushUpload(contentType: String?, headerFileName: String?, data: Data) -> IOSSyncBinaryPushNormalized {
    let ct = contentType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    let baseMime = ct.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
    guard baseMime == "multipart/form-data", let boundary = iosSyncMultipartBoundary(fromLowercasedContentType: ct),
          let part = iosSyncExtractRelevantMultipartPart(body: data, boundary: boundary) else {
        let mime = baseMime.isEmpty ? "application/octet-stream" : baseMime
        return IOSSyncBinaryPushNormalized(payload: data, mimeForHeuristic: mime, filenameForExtensionGuard: headerFileName)
    }
    let parsed = iosSyncParsePartContentTypeAndFilename(headerText: part.headerText)
    let mime = parsed.mime?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "application/octet-stream"
    let name = parsed.filename ?? headerFileName
    return IOSSyncBinaryPushNormalized(payload: part.body, mimeForHeuristic: mime, filenameForExtensionGuard: name)
}

/// Returns a non-empty string if `binary/push` should be inserted as plain text (same as `text/push`); otherwise `nil`.
func iosSyncBinaryPushPromotedPlainText(
    normalized: IOSSyncBinaryPushNormalized,
    itemKindHeader: String?
) -> String? {
    let kind = itemKindHeader?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    if kind == "file" || kind == "image" { return nil }
    let data = normalized.payload
    if iosSyncDataAppearsToBeBinaryBlob(data) { return nil }

    let ext = ((normalized.filenameForExtensionGuard ?? "") as NSString).pathExtension.lowercased()
    if !ext.isEmpty, iosSyncBinaryPushFileExtensionsAlwaysPreserveAsFile.contains(ext) {
        return nil
    }

    let mime = normalized.mimeForHeuristic.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? ""
    let base = mime.lowercased()
    if base == "text/plain" || base == "application/octet-stream" {
        guard let s = String(data: data, encoding: .utf8) else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : s
    }
    return nil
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

/// Turns an uploaded, saved file into a `fileURL` `ClipboardItem` (same as LAN receive).
func iosSyncMakeFileURLClipboardItem(fileURL: URL) -> ClipboardItem? {
    let path = fileURL.path
    guard FileManager.default.fileExists(atPath: path) else { return nil }
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
          let n = attrs[.size] as? NSNumber else { return nil }
    let size = n.intValue
    let urlLine = fileURL.absoluteString
    let data = Data(urlLine.utf8)
    let search = ClipboardItem.searchTextForFilePaths([path])
    let preview: Data? = ClipboardItem.shouldPregenerateListPreviewForFilesystemImage(at: fileURL)
        ? ClipboardItem.generatePreviewThumbnailDataFromImageFile(at: fileURL)
        : nil
    return ClipboardItem(
        pasteboardType: .fileURL,
        data: data,
        previewData: preview,
        timestamp: Int64(Date().timeIntervalSince1970),
        appPath: "ios-sync://iphone",
        appName: NSLocalizedString("iOS 同步", comment: "App name for iOS sync clipboard item"),
        searchText: search,
        contentLength: max(1, size),
        tagId: -1,
        receivedFromLAN: true
    )
}
