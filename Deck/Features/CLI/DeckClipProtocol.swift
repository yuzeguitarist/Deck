// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

nonisolated enum DeckClipProtocol {
    static let magic: (UInt8, UInt8) = (0xDE, 0xCC)
    static let headerSize = 6  // 2 (magic) + 4 (length)
    static let maxPayloadSize: UInt32 = 16 * 1024 * 1024
    static let protocolVersion: UInt32 = 1
    static let sessionTTL: UInt64 = 300  // 5 minutes
    static let timestampWindow: UInt64 = 30  // ±30 seconds
    /// Upper bound on replay-tracked nonces per connection (after time-based pruning).
    static let maxTrackedNonces = 4096
}

nonisolated enum DeckClipClipboardLimits {
    static let defaultListLimit = 20
    static let maxItemsLimit = 50
    static let itemSnippetCharacters = 2_500
    static let latestTextCharacters = 12_000
}

nonisolated enum DeckClipScriptPluginLimits {
    static let defaultListLimit = 30
    static let maxListLimit = 100
}
