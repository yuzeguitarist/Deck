// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

enum ClipboardTypeOption: String, AppEnum {
    case all = "all"
    case text = "text"
    case image = "image"
    case file = "file"
    case url = "url"
    case code = "code"
    case color = "color"
    
    nonisolated static let typeDisplayRepresentation: TypeDisplayRepresentation = "剪贴板类型"
    
    nonisolated static let caseDisplayRepresentations: [ClipboardTypeOption: DisplayRepresentation] = [
        .all: "全部",
        .text: "文本",
        .image: "图片",
        .file: "文件",
        .url: "链接",
        .code: "代码",
        .color: "颜色"
    ]
    
    func toItemTypes() -> [String]? {
        switch self {
        case .all: return nil
        case .text: return ["text"]
        case .image: return ["image"]
        case .file: return ["file"]
        case .url: return ["url"]
        case .code: return ["code"]
        case .color: return ["color"]
        }
    }
}
