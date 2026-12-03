// Copyright © 2024–2026 Yuze Pan. All rights reserved.

import AppKit
import Observation
import UniformTypeIdentifiers
import QuickLookThumbnailing
import PDFKit
import ImageIO

struct FigmaClipboardMeta: Decodable {
    let fileKey: String?
    let pasteID: Int?
    let dataType: String?
}
