// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import UniformTypeIdentifiers

/// Something that goes with the next message: a clip, a file, a picture or a long paste.
struct AIChatAttachment: Identifiable {
    enum State: Equatable {
        case loading
        case ready(AIMessageAttachment)
        case failed(String)
    }

    let id: UUID
    let name: String
    let symbol: String
    var state: State

    init(name: String, symbol: String, state: State) {
        id = UUID()
        self.name = name
        self.symbol = symbol
        self.state = state
    }

    init(_ attachment: AIMessageAttachment) {
        self.init(name: Self.name(of: attachment), symbol: Self.symbol(of: attachment.type), state: .ready(attachment))
    }

    /// Whether the name is one of a file, whose end says what it is.
    var isFileName: Bool {
        let ending = (name as NSString).pathExtension
        return (1...8).contains(ending.count) && ending.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    var content: AIMessageAttachment? {
        if case .ready(let attachment) = state { attachment } else { nil }
    }

    /// The name of a file, or the beginning of a text.
    static func name(of attachment: AIMessageAttachment) -> String {
        guard ![.picture, .folder].contains(attachment.type) else { return attachment.displayText }
        let text = attachment.fullContent.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = attachment.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        let excerpt = shown.hasSuffix("...") ? String(shown.dropLast(3)) : shown
        guard shown.isEmpty || text.hasPrefix(excerpt) else { return shown }
        return firstLine(of: text) ?? shown
    }

    private static func firstLine(of text: String) -> String? {
        String(text.prefix(200)).split(whereSeparator: \.isNewline).first.map(String.init)
    }

    static func symbol(of type: AIAttachmentType) -> String {
        switch type {
        case .text: return "doc.text"
        case .url: return "link"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .color: return "paintpalette"
        case .picture: return "photo"
        case .folder: return "folder"
        }
    }

    static func symbol(of file: URL) -> String {
        if file.hasDirectoryPath || (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { return "folder" }
        let type = UTType(filenameExtension: file.pathExtension) ?? .data
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .sourceCode) { return "chevron.left.forwardslash.chevron.right" }
        return "doc.text"
    }

    // MARK: - Clips

    /// Whether there is something in a clip that a model can read or see.
    static func canAttach(_ clip: ClipboardItem) -> Bool {
        AIMessageAttachment.text(of: clip) != nil || clip.itemType == .image || clip.normalizedFilePaths.count == 1
    }

    static func name(of clip: ClipboardItem) -> String {
        if let text = AIMessageAttachment.text(of: clip) { return name(of: text) }
        if let path = clip.normalizedFilePaths.first { return (path as NSString).lastPathComponent }
        return clip.ocrTextForImage.flatMap(firstLine(of:)) ?? NSLocalizedString("图片", comment: "AI chat attachment: a picture without a name")
    }

    static func symbol(of clip: ClipboardItem) -> String {
        if let text = AIMessageAttachment.text(of: clip) { return symbol(of: text.type) }
        return clip.normalizedFilePaths.first.map { symbol(of: URL(fileURLWithPath: $0)) } ?? "photo"
    }
}
