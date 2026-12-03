// Copyright © 2024–2026 Yuze Pan. All rights reserved.

import AppKit
import Dispatch
import Observation
@preconcurrency import SQLite

struct AIClipboardSearchResult {
    let items: [ClipboardItem]
    let usedMode: SearchMode
}
