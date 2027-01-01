// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct DeckTag: Identifiable, Equatable, Codable {
    let id: Int
    var name: String
    var colorIndex: Int
    var isSystem: Bool

    nonisolated static let importantTagId: Int = -2
    nonisolated static let autoDeleteTagIds = [-1, HistoryRecord.sensitiveTagId]
    
    static let colorPalette: [Color] = [
        .gray.opacity(0.8),
        // Row 1
        .blue,
        .green,
        .purple,
        .red,
        .orange,
        .yellow,
        .pink,
        Color(red: 0.95, green: 0.3, blue: 0.3),  // bright red
        // Row 2
        .cyan,
        .brown,
        .indigo,
        .mint,
        .teal,
        Color(red: 0.6, green: 0.4, blue: 0.8),   // lavender
        Color(red: 0.95, green: 0.6, blue: 0.7),  // coral pink
        Color(red: 0.4, green: 0.7, blue: 0.4),   // grass green
        Color(red: 0.28, green: 0.55, blue: 0.9)  // sky blue
    ]
    
    var color: Color {
        get {
            guard colorIndex >= 0, colorIndex < DeckTag.colorPalette.count else {
                return .gray
            }
            return DeckTag.colorPalette[colorIndex]
        }
        set {
            if let index = DeckTag.colorPalette.firstIndex(of: newValue) {
                colorIndex = index
            } else {
                colorIndex = 0
            }
        }
    }

    var colorHex: String {
        // colorIndex serves as a simple identifier.
        return String(colorIndex)
    }

    static func colorIndex(from hex: String) -> Int {
        min(max(Int(hex) ?? 0, 0), colorPalette.count - 1)
    }

    var sharedTag: LANSharedTag {
        LANSharedTag(name: name, colorHex: colorHex, role: isImportant ? .important : .personal)
    }

    static func sharedMetadata(for item: ClipboardItem, overrideTag: DeckTag? = nil) -> LANSharedTag? {
        (overrideTag ?? assignableTags.first(where: { $0.id == item.tagId }))?.sharedTag
    }
    
    var typeFilter: [String]? {
        guard isSystem else { return nil }
        
        // Filter by itemType (ClipItemType.rawValue), not pasteboardType
        // Use internal tag IDs for system tags
        switch id {
        case 2:
            return ["text", "richText", "url", "color", "code"]
        case 3:
            return ["image"]
        case 4:
            return ["file"]
        default:
            return nil
        }
    }

    var isImportant: Bool {
        id == DeckTag.importantTagId
    }

    /// Whether a person gives it to items: their own tags, and Important. The others sort by kind.
    var isAssignable: Bool { !isSystem || isImportant }
    
    init(id: Int, name: String, color: Color, isSystem: Bool) {
        self.id = id
        self.name = name
        self.isSystem = isSystem

        if let index = DeckTag.colorPalette.firstIndex(of: color) {
            colorIndex = index
        } else {
            colorIndex = 0
        }
    }

    /// Creates a tag directly from colorIndex (used for received shared groups).
    init(id: Int, name: String, colorIndex: Int, isSystem: Bool) {
        self.id = id
        self.name = name
        self.colorIndex = min(max(colorIndex, 0), DeckTag.colorPalette.count - 1)
        self.isSystem = isSystem
    }
    
    static var important: DeckTag {
        DeckTag(id: importantTagId, name: String(localized: "重要"), color: .red, isSystem: true)
    }

    /// System tags with localized names.
    static var systemTags: [DeckTag] {
        [
            DeckTag(id: 1, name: String(localized: "全部"), color: .gray.opacity(0.8), isSystem: true),
            DeckTag(id: 2, name: String(localized: "文本"), color: .blue, isSystem: true),
            DeckTag(id: 3, name: String(localized: "图片"), color: .green, isSystem: true),
            DeckTag(id: 4, name: String(localized: "文件"), color: .purple, isSystem: true),
            important
        ]
    }

    static var assignableTags: [DeckTag] {
        (systemTags + DeckUserDefaults.userTags).filter(\.isAssignable)
    }
}
