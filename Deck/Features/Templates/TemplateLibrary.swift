// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Template item metadata (UserDefaults only; large payloads are managed by `TemplatePayloadStore`)
struct TemplateItemIndex: Codable, Equatable, Identifiable {
    let id: UUID
    let libraryId: UUID
    let uniqueId: String
    let pasteboardTypeRaw: String
    let searchText: String
    let contentLength: Int
    let itemTypeRaw: String
    let addedAt: Int64
    var sortOrder: Int
}

struct TemplateLibrary: Identifiable, Equatable, Codable {
    let id: UUID
    var name: String
    var colorIndex: Int
    let createdAt: Int64
    var updatedAt: Int64

    static let colorPalette: [Color] = DeckTag.colorPalette

    var color: Color {
        get {
            guard colorIndex >= 0, colorIndex < Self.colorPalette.count else {
                return .blue
            }
            return Self.colorPalette[colorIndex]
        }
        set {
            if let index = Self.colorPalette.firstIndex(of: newValue) {
                colorIndex = index
            } else {
                colorIndex = 1
            }
        }
    }

    init(id: UUID = UUID(), name: String, colorIndex: Int = 1) {
        self.id = id
        self.name = name
        self.colorIndex = min(max(colorIndex, 0), Self.colorPalette.count - 1)
        self.createdAt = Int64(Date().timeIntervalSince1970)
        self.updatedAt = self.createdAt
    }
}

struct TemplateItem: Identifiable, Equatable, Codable {
    let id: UUID
    let libraryId: UUID
    let uniqueId: String

    let pasteboardTypeRaw: String
    let data: Data
    let previewData: Data?
    let searchText: String
    let contentLength: Int
    let itemTypeRaw: String

    let addedAt: Int64
    var sortOrder: Int

    var pasteboardType: NSPasteboard.PasteboardType {
        NSPasteboard.PasteboardType(pasteboardTypeRaw)
    }

    var itemType: ClipItemType {
        ClipItemType(rawValue: itemTypeRaw) ?? .text
    }

    init(from item: ClipboardItem, libraryId: UUID, sortOrder: Int = 0) {
        self.id = UUID()
        self.libraryId = libraryId
        self.uniqueId = item.uniqueId
        self.pasteboardTypeRaw = item.pasteboardType.rawValue
        self.data = item.data
        self.previewData = item.previewData
        self.searchText = item.searchText
        self.contentLength = item.contentLength
        self.itemTypeRaw = item.itemType.rawValue
        self.addedAt = Int64(Date().timeIntervalSince1970)
        self.sortOrder = sortOrder
    }

    func toClipboardItem() -> ClipboardItem {
        ClipboardItem(
            pasteboardType: pasteboardType,
            data: data,
            previewData: previewData,
            timestamp: addedAt,
            appPath: "",
            appName: NSLocalizedString("模版库", comment: "Template Library"),
            searchText: searchText,
            contentLength: contentLength,
            tagId: -1
        )
    }

    /// For the persisted index (excludes data / previewData, and omits plaintext searchText in Security Mode, D09)
    func toIndex(redactSearchText: Bool = DeckUserDefaults.securityModeEnabled) -> TemplateItemIndex {
        TemplateItemIndex(
            id: id,
            libraryId: libraryId,
            uniqueId: uniqueId,
            pasteboardTypeRaw: pasteboardTypeRaw,
            searchText: redactSearchText ? "" : searchText,
            contentLength: contentLength,
            itemTypeRaw: itemTypeRaw,
            addedAt: addedAt,
            sortOrder: sortOrder
        )
    }

    /// Restores from the disk payload plus the index
    init(index: TemplateItemIndex, data: Data, previewData: Data?, searchText: String? = nil) {
        self.id = index.id
        self.libraryId = index.libraryId
        self.uniqueId = index.uniqueId
        self.pasteboardTypeRaw = index.pasteboardTypeRaw
        self.data = data
        self.previewData = previewData
        self.searchText = searchText ?? index.searchText
        self.contentLength = index.contentLength
        self.itemTypeRaw = index.itemTypeRaw
        self.addedAt = index.addedAt
        self.sortOrder = index.sortOrder
    }
}
