// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// A row of the history as other devices can use it, decrypted and without its data.
nonisolated struct HistoryRecord: Sendable, Equatable {
    static let sensitiveTagId = 999

    let id: Int64
    let uniqueId: String
    /// The uniform type identifier of the data.
    let type: String
    let itemType: String
    let timestamp: Int64
    let appPath: String
    let appName: String
    let title: String
    let text: String
    let length: Int
    let tagId: Int
    let isTemporary: Bool
    let hasArchive: Bool
    /// A file that came from another device and has its own folder among the received files.
    var isReceived = false
    /// Whether this row was received via LAN Sharing (never re-exported as a local file URL, N12).
    var receivedFromLAN = false

    var isFile: Bool { type == "public.file-url" }
    var isImage: Bool { itemType == "image" }

    static func staysHere(isTemporary: Bool, tagId: Int) -> Bool {
        isTemporary || tagId == sensitiveTagId
    }

    /// Files stay on this Mac as well, except a picture, which other devices get as a picture, and a file that came
    /// from another device. LAN-received file URLs are excluded from sync export (N12).
    var canLeave: Bool {
        !Self.staysHere(isTemporary: isTemporary, tagId: tagId)
            && type != "com.deck.unsupported"
            && !(receivedFromLAN && isFile)
            && (isReceived || itemType != "file" && (!isFile || isImage))
    }
}
