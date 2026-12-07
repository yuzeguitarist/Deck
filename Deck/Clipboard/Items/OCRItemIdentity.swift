// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

nonisolated struct OCRItemIdentity: Hashable, Sendable {
    let id: Int64
    let uniqueId: String
    let storageGeneration: UInt64
    let isEncrypted: Bool

    var isCurrent: Bool {
        DeckSQLManager.shared.currentStorageGeneration == storageGeneration &&
            DeckUserDefaults.securityModeEnabled == isEncrypted
    }
}
