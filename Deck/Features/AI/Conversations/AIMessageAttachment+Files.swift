// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Clips, files, pictures and long pastes as something to send with a message. Everything but a
// picture becomes text here.

import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

extension AIMessageAttachment {
    struct Unreadable: LocalizedError {
        var errorDescription: String?
    }

    static func text(_ text: String) -> AIMessageAttachment {
        AIMessageAttachment(type: .text, displayText: String(text.prefix(40)), fullContent: text, ocrText: nil, sourceItemId: nil)
    }

    /// A clip: its text, the picture in it, or the file it names.
    @MainActor
    static func clip(_ item: ClipboardItem) async throws -> AIMessageAttachment {
        if let text = text(of: item) { return text }
        let source = item.id.map(String.init) ?? item.uniqueId
        guard let path = item.normalizedFilePaths.first else {
            return try await picture(item.resolvedData() ?? Data(), source: source, text: item.ocrTextForImage)
        }
        var attachment = try await file(at: URL(fileURLWithPath: path))
        attachment.sourceItemId = source
        return attachment
    }

    private static let sizeLimit = 25 * 1024 * 1024

    static func file(at link: URL) async throws -> AIMessageAttachment {
        let url = link.resolvingSymlinksInPath()
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isDirectoryKey, .isPackageKey])
        if values.isDirectory == true, values.isPackage != true { return try await folder(at: url) }
        guard values.isRegularFile == true else {
            throw Unreadable(errorDescription: NSLocalizedString("不支持此文件类型", comment: "AI chat attachment: unsupported kind of file"))
        }
        guard (values.fileSize ?? 0) <= sizeLimit else {
            throw Unreadable(errorDescription: NSLocalizedString("文件太大", comment: "AI chat attachment: file is too large"))
        }
        let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: url) }.value
        return try await file(data, name: url.lastPathComponent)
    }

    /// Creates an attachment for a folder.
    static func folder(at url: URL) async throws -> AIMessageAttachment {
        let overview = try await Task.detached(priority: .userInitiated) { try AIFolderReader.overview(of: url) }.value
        return AIMessageAttachment(
            type: .folder, displayText: url.lastPathComponent, fullContent: overview, ocrText: nil, sourceItemId: nil,
            path: url.path)
    }

    /// The text of a file, or the picture in it.
    static func file(_ data: Data, name: String) async throws -> AIMessageAttachment {
        if isPicture(data, name: name) { return try await picture(data, name: name) }
        let text = try await Task.detached(priority: .userInitiated) { try Self.text(in: data, name: name) }.value
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Unreadable(errorDescription: NSLocalizedString("找不到可读取的文字", comment: "AI chat attachment: file without text"))
        }
        // The model sees the name too.
        return AIMessageAttachment(
            type: type(of: name).conforms(to: .sourceCode) ? .code : .text, displayText: name, fullContent: name + "\n\n" + text, ocrText: nil, sourceItemId: nil)
    }

    /// A picture. The text in it is looked for when a model that cannot see it is asked.
    static func picture(_ data: Data, name: String? = nil, source: String? = nil, text: String? = nil) async throws -> AIMessageAttachment {
        guard let picture = await Task.detached(priority: .userInitiated, operation: { AIPicture(data) }).value else {
            throw Unreadable(errorDescription: NSLocalizedString("不支持此文件类型", comment: "AI chat attachment: unsupported kind of file"))
        }
        return AIMessageAttachment(
            type: .picture, displayText: name ?? NSLocalizedString("粘贴的图片", comment: "AI chat attachment: name of a pasted picture"),
            fullContent: text ?? "", ocrText: text, sourceItemId: source, picture: picture)
    }

    /// The text in a picture; empty when there is none.
    static func text(in picture: Data) async -> String {
        let found = await withCheckedContinuation { continuation in
            OCRService.shared.recognizeText(from: picture) { continuation.resume(returning: $0) }
        }
        return found?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private nonisolated static func type(of name: String) -> UTType {
        UTType(filenameExtension: (name as NSString).pathExtension) ?? .data
    }

    nonisolated static func isPicture(_ data: Data, name: String) -> Bool {
        let type = type(of: name)
        return type.conforms(to: .image) && !type.conforms(to: .svg)
            || type == .data && CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType) != nil
    }

    /// The text of a file that is no picture.
    nonisolated static func text(in data: Data, name: String) throws -> String {
        let type = type(of: name)
        if type.conforms(to: .pdf) || data.starts(with: Data("%PDF".utf8)) { return PDFDocument(data: data)?.string ?? "" }
        let documents: [(type: UTType?, format: NSAttributedString.DocumentType)] = [
            (.rtf, .rtf), (UTType("com.microsoft.word.doc"), .docFormat),
            (UTType("org.openxmlformats.wordprocessingml.document"), .officeOpenXML), (UTType("org.oasis-open.opendocument.text"), .openDocument)
        ]
        for document in documents {
            guard let known = document.type, type.conforms(to: known),
                  let text = try? NSAttributedString(data: data, options: [.documentType: document.format], documentAttributes: nil) else { continue }
            return text.string
        }
        // Text has no zero bytes, except in UTF-16.
        let isUTF16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        guard isUTF16 || !data.prefix(8_192).contains(0) else {
            throw Unreadable(errorDescription: NSLocalizedString("不支持此文件类型", comment: "AI chat attachment: unsupported kind of file"))
        }
        if isUTF16 { return String(data: data, encoding: .utf16) ?? "" }
        if let text = String(data: data, encoding: .utf8) { return text }
        var converted: NSString?
        NSString.stringEncoding(for: data, encodingOptions: nil, convertedString: &converted, usedLossyConversion: nil)
        return converted as String? ?? String(decoding: data, as: UTF8.self)
    }
}
