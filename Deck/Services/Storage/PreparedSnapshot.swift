// Copyright © 2024–2026 Yuze Pan. All rights reserved.

import AppKit
import Dispatch
import Observation
@preconcurrency import SQLite

struct PreparedSnapshot: @unchecked Sendable {
    let items: [ClipboardItem]
    let totalCount: Int
    let hasMoreData: Bool
    let cursor: DeckSQLManager.RowCursor?
}
