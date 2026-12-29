// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import UniformTypeIdentifiers

/// A file that people read as text, whatever its name says or whether the Mac knows its kind.
nonisolated struct TextFile: Equatable, Sendable {
    let text: String
    /// Whether the text goes on after the part that was read.
    let isCut: Bool

    /// Nil for a folder, for a file whose bytes are no text, and for one that is only in the cloud, which
    /// reading would download.
    init?(path: String, limit: Int = MarkdownPreviewRenderer.fileReadLimitBytes) {
        var status = stat()
        guard stat(path, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_flags & UInt32(SF_DATALESS) == 0,
              let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit), !data.isEmpty else { return nil }
        let isCut = data.count < Int(status.st_size)
        guard let text = Self.text(in: data, isCut: isCut) else { return nil }
        self.text = text
        self.isCut = isCut
    }

    /// The text that the bytes stand for. Nil when they hold control characters that no text has.
    static func text(in data: Data, isCut: Bool = false) -> String? {
        let isUTF16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        guard isUTF16 || isText(data) else { return nil }
        // The end of a part can lie inside a character, which has up to four bytes.
        let unicode = (0...(isCut ? 3 : 0)).lazy.compactMap { String(data: data.dropLast($0), encoding: isUTF16 ? .utf16 : .utf8) }.first
        if isUTF16 { return unicode.flatMap { isText($0.utf16) ? $0 : nil } }
        if let unicode { return unicode }
        var text: NSString?
        NSString.stringEncoding(for: data, encodingOptions: nil, convertedString: &text, usedLossyConversion: nil)
        return text as String?
    }

    /// The control characters of plain text are those that `file` of the system takes for it: from the bell to the
    /// carriage return, and escape.
    private static func isText(_ units: some Sequence<some FixedWidthInteger>) -> Bool {
        units.allSatisfy { $0 >= 0x20 && $0 != 0x7F || (0x07...0x0D).contains($0) || $0 == 0x1B }
    }

    /// The language of a file by its name. `unknown` is a notation that has no colors of its own, and nil is
    /// a text in no notation: one that the system knows as such, or one without an extension.
    static func language(ofFileNamed name: String) -> SmartTextService.CodeLanguage? {
        let suffix = (name as NSString).pathExtension.lowercased()
        guard !suffix.isEmpty else { return nil }
        let languages = SmartTextService.CodeLanguage.allCases.filter { $0 != .unknown }
        if let language = languages.first(where: { $0.fileExtensions.contains(suffix) }) { return language }
        guard let type = UTType(filenameExtension: suffix) else { return .unknown }
        if let language = languages.first(where: { UTType(filenameExtension: $0.fileExtension).map(type.conforms) == true }) { return language }
        return type.conforms(to: .plainText) && !type.conforms(to: .sourceCode) ? nil : .unknown
    }
}
