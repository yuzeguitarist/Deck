// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation

enum OrbitClipboardItemType: String, Codable {
    case text
    case richText
    case image
    case file
    case url
    case color
    case code
}

struct DeckOrbitClipboardSummary: Codable, Identifiable, Equatable {
    let uniqueId: String
    let itemType: String
    let pasteboardType: String
    let title: String
    let subtitle: String?
    let previewText: String?
    let previewImageData: Data?
    let timestamp: Int64
    let appName: String
    let appPath: String
    let filePaths: [String]?
    let urlString: String?
    let isTemporary: Bool

    var id: String { uniqueId }
}

extension DeckOrbitClipboardSummary {
    var itemTypeValue: OrbitClipboardItemType {
        OrbitClipboardItemType(rawValue: itemType) ?? .text
    }

    var displayTitle: String {
        if let previewText, !previewText.isEmpty {
            return previewText
        }
        return title
    }

    var previewImage: NSImage? {
        guard let previewImageData else { return nil }
        return NSImage(data: previewImageData)
    }

    var primaryFilePath: String? {
        filePaths?.first
    }
}

struct DeckOrbitClipboardPayload: Codable, Equatable {
    let uniqueId: String
    let itemType: String
    let pasteboardType: String
    let text: String?
    let urlString: String?
    let filePaths: [String]?
    let imageData: Data?
}

extension DeckOrbitClipboardPayload {
    var itemTypeValue: OrbitClipboardItemType {
        OrbitClipboardItemType(rawValue: itemType) ?? .text
    }
}
