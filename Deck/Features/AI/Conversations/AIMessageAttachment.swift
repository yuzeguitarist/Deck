// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated enum AIAttachmentType: String, Codable, Sendable, Equatable {
    case text
    case url
    case code
    case color
    case imageOCR = "image_ocr"
}

nonisolated struct AIMessageAttachment: Codable, Sendable, Equatable {
    static let maxFullContentCharacters = 120_000

    var type: AIAttachmentType
    var displayText: String
    var fullContent: String
    var ocrText: String?
    var sourceItemId: String?

    init(
        type: AIAttachmentType,
        displayText: String,
        fullContent: String,
        ocrText: String?,
        sourceItemId: String?
    ) {
        self.type = type
        self.displayText = displayText
        self.fullContent = Self.limitedFullContent(fullContent)
        self.ocrText = ocrText.map(Self.limitedFullContent)
        self.sourceItemId = sourceItemId
    }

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
            sourceItemId: sourceItemId
        )
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case displayText
        case fullContent
        case ocrText
        case sourceItemId
    }

    private static func limitedFullContent(_ text: String) -> String {
        guard text.count > maxFullContentCharacters else {
            return text
        }

        return String(text.prefix(maxFullContentCharacters))
            + "\n\n[Deck truncated this AI attachment from \(text.count) to \(maxFullContentCharacters) characters to keep memory usage stable.]"
    }

    @MainActor
    static func fromClipboardItem(_ item: ClipboardItem) -> AIMessageAttachment? {
        switch item.itemType {
        case .text:
            return AIMessageAttachment(
                type: .text,
                displayText: item.searchText.aiAttachmentPreview(maxCharacters: 9),
                fullContent: item.searchText,
                ocrText: nil,
                sourceItemId: item.id.map(String.init) ?? item.uniqueId
            )
        case .url:
            return AIMessageAttachment(
                type: .url,
                displayText: item.searchText.aiAttachmentPreview(maxCharacters: 9),
                fullContent: item.searchText,
                ocrText: nil,
                sourceItemId: item.id.map(String.init) ?? item.uniqueId
            )
        case .code:
            return AIMessageAttachment(
                type: .code,
                displayText: item.searchText.aiAttachmentPreview(maxCharacters: 9),
                fullContent: item.searchText,
                ocrText: nil,
                sourceItemId: item.id.map(String.init) ?? item.uniqueId
            )
        case .color:
            let content = item.searchText
            return AIMessageAttachment(
                type: .color,
                displayText: content.aiAttachmentPreview(maxCharacters: 9),
                fullContent: content,
                ocrText: nil,
                sourceItemId: item.id.map(String.init) ?? item.uniqueId
            )
        case .image:
            guard let ocr = item.ocrTextForImage, !ocr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return AIMessageAttachment(
                type: .imageOCR,
                displayText: ocr.aiAttachmentPreview(maxCharacters: 9),
                fullContent: ocr,
                ocrText: ocr,
                sourceItemId: item.id.map(String.init) ?? item.uniqueId
            )
        case .richText, .file:
            return nil
        }
    }
}
