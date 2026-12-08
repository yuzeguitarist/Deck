// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated enum AIAttachmentType: String, Codable, Sendable, Equatable {
    case text
    case url
    case code
    case color
    /// The picture itself for models that can see it, and the text in it for the others.
    case picture = "image_ocr"
    /// A folder the model can read. The attachment stores its path and an overview of its contents.
    case folder
}

nonisolated struct AIMessageAttachment: Codable, Sendable, Equatable {
    static let maxFullContentCharacters = 120_000

    var type: AIAttachmentType
    var displayText: String
    var fullContent: String
    var ocrText: String?
    var sourceItemId: String?
    var picture: AIPicture?
    /// Path of an attached folder.
    var path: String?

    init(
        type: AIAttachmentType,
        displayText: String,
        fullContent: String,
        ocrText: String?,
        sourceItemId: String?,
        picture: AIPicture? = nil,
        path: String? = nil
    ) {
        self.type = type
        self.displayText = displayText
        self.fullContent = Self.limitedFullContent(fullContent)
        self.ocrText = ocrText.map(Self.limitedFullContent)
        self.sourceItemId = sourceItemId
        self.picture = picture
        self.path = path
    }

    /// Whether the model gets the picture itself.
    var isSeen: Bool { picture?.data != nil }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(AIAttachmentType.self, forKey: .type)
        let displayText = try container.decode(String.self, forKey: .displayText)
        let fullContent = try container.decode(String.self, forKey: .fullContent)
        let ocrText = try container.decodeIfPresent(String.self, forKey: .ocrText)
        let sourceItemId = try container.decodeIfPresent(String.self, forKey: .sourceItemId)
        self.init(
            type: type,
            displayText: displayText,
            fullContent: fullContent,
            ocrText: ocrText,
            sourceItemId: sourceItemId,
            picture: try container.decodeIfPresent(AIPicture.self, forKey: .picture),
            path: try container.decodeIfPresent(String.self, forKey: .path)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case displayText
        case fullContent
        case ocrText
        case sourceItemId
        case picture
        case path
    }

    private static func limitedFullContent(_ text: String) -> String {
        guard text.count > maxFullContentCharacters else {
            return text
        }

        return String(text.prefix(maxFullContentCharacters))
            + "\n\n[Deck truncated this AI attachment from \(text.count) to \(maxFullContentCharacters) characters to keep memory usage stable.]"
    }

    /// A clip that is text. Pictures and files have to be read first (see `clip`).
    @MainActor
    static func text(of item: ClipboardItem) -> AIMessageAttachment? {
        let type: AIAttachmentType
        switch item.itemType {
        case .text, .richText: type = .text
        case .url: type = .url
        case .code: type = .code
        case .color: type = .color
        case .image, .file: return nil
        }
        guard !item.isFileURLImage, !item.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return AIMessageAttachment(
            type: type, displayText: item.searchText.aiAttachmentPreview(maxCharacters: 9), fullContent: item.searchText, ocrText: nil,
            sourceItemId: item.id.map(String.init) ?? item.uniqueId)
    }
}
