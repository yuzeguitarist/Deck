// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Observation
import UniformTypeIdentifiers
import QuickLookThumbnailing
import PDFKit
import ImageIO

enum ClipItemType: String, Codable, Sendable {
    case text
    case richText
    case image
    case file
    case url
    case color
    case code
    
    var displayName: String {
        switch self {
        case .text: return NSLocalizedString("文本", comment: "Text")
        case .richText: return NSLocalizedString("富文本", comment: "Rich Text")
        case .image: return NSLocalizedString("图片", comment: "Image")
        case .file: return NSLocalizedString("文件", comment: "File")
        case .url: return NSLocalizedString("链接", comment: "URL")
        case .color: return NSLocalizedString("颜色", comment: "Color")
        case .code: return NSLocalizedString("代码", comment: "Code")
        }
    }
    
    var icon: String {
        switch self {
        case .text: return "doc.text"
        case .richText: return "doc.richtext"
        case .image: return "photo"
        case .file: return "doc"
        case .url: return "link"
        case .color: return "paintpalette"
        case .code: return "chevron.left.forwardslash.chevron.right"
        }
    }
}
