// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

struct PreparedSnapshot: @unchecked Sendable {
    /// What a list was read from. Once any of it changes, the list is read again.
    struct Source: Equatable, Sendable {
        let storageGeneration: UInt64
        let encryptedScope: UInt64?
        let revision: UInt64
    }

    let source: Source
    let window: HistoryWindow<ClipboardItem>

    var items: [ClipboardItem] { window.items }
}
