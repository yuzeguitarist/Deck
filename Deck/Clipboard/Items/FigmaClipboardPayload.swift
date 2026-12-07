// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

struct FigmaClipboardPayload {
    let html: String
    let figmaBase64: String
    let figmetaBase64: String?
    let meta: FigmaClipboardMeta?
    let sourceURL: String?
    let pasteboardTypes: [String]
}
