// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension Notification.Name {
    static let clipboardPauseStateChanged = Notification.Name("clipboardPauseStateChanged")
    static let databaseError = Notification.Name("databaseError")
    /// A clip is in the history now. The object is the ClipboardItem.
    static let clipboardItemSaved = Notification.Name("clipboardItemSaved")
    /// Another device announced a copy. Its data may still be on that device.
    static let remoteClipboardDetected = Notification.Name("remoteClipboardDetected")
    /// The history is in another folder now.
    static let historyStorageChanged = Notification.Name("historyStorageChanged")
    /// The person's tags or their order changed.
    static let tagsChanged = Notification.Name("tagsChanged")
    /// Security Mode encryption was enabled or disabled.
    static let deckSecurityModeDidChange = Notification.Name("com.yuzeguitar.Deck.securityModeDidChange")
}
