// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

struct PreparedSnapshot: @unchecked Sendable {
    struct Source: Equatable, Sendable {
        let storageGeneration: UInt64
        let encryptedScope: UInt64?
    }

    let source: Source
    let items: [ClipboardItem]
    let totalCount: Int
    let hasMoreData: Bool
    let cursor: DeckSQLManager.RowCursor?
}
