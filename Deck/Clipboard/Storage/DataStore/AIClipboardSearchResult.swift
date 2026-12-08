// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

struct AIClipboardSearchResult {
    let items: [ClipboardItem]
    let usedMode: SearchMode
    /// Whether matches were left out.
    var hasMore = false
}
