// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Darwin

/// Shared marker for synthetic `CGEvent`s posted by Deck (paste replay, typing paste, fallback copy).
///
/// Checking both `eventSourceUserData` and `eventSourceUnixProcessID == getpid()` prevents
/// feedback loops when Paste Stack intercepts `⌘V`, passes Panel pastes through cleanly,
/// and prevents other processes from spoofing the marker.
nonisolated enum DeckSyntheticKeyboardEvent {
    static let marker: Int64 = 0x4445_434B_5459_5045

    static func mark(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: marker)
    }

    static func isFromDeck(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) == marker
            && pid_t(event.getIntegerValueField(.eventSourceUnixProcessID)) == getpid()
    }
}
