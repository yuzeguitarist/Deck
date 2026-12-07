// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Dispatch
import Observation
@preconcurrency import SQLite

struct AIClipboardSearchResult {
    let items: [ClipboardItem]
    let usedMode: SearchMode
}
