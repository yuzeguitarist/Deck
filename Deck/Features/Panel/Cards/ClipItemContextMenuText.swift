// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum ClipItemContextMenuText {
    static let rename = String(localized: "重命名")
    static let pasteOCRText = String(localized: "粘贴 OCR 文本")
    static let copyOCRText = String(localized: "复制图片OCR文本")
    static let openInDefaultBrowser = String(localized: "在默认浏览器中打开")
    static let showQRCode = String(localized: "显示二维码")
    static let unmarkImportant = String(localized: "取消重要")
    static let markImportant = String(localized: "标记为重要")
    static let unmarkTemporary = String(localized: "取消临时")
    static let markTemporary = String(localized: "标记为临时")
    static let steganography = String(localized: "隐写")
    static let stegoToImage = String(localized: "隐写到图片...")
    static let stegoToText = String(localized: "隐写为文本")
    static let decodeStego = String(localized: "解密隐写")
    static let systemShare = String(localized: "系统分享")
}
