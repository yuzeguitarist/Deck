// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// What is known of a clip after the changes of other devices, reduced to what the history keeps.
nonisolated struct RemoteClip: Sendable, Equatable {
    enum Tag: Sendable, Equatable {
        /// No device ever gave the clip a tag.
        case never
        case none
        case local(Int)
        /// The clip came before its tag.
        case unknown
    }

    enum Life: Sendable, Equatable {
        case alive
        /// Seconds since 1970, or nil when nothing but the fact is known.
        case deleted(Int64?)
    }

    let uniqueId: String
    let life: Life
    var used: Int64 = 0
    /// Nil when no device ever named the clip.
    var title: String?
    var tag: Tag = .never
    var recognized = ""
    /// Whether this Deck can show what the clip contains.
    var isKnownKind = true
    /// A remote content field that requires its own original before the clip can be shown.
    var requiredOriginal: String?
}

/// A known app takes precedence over a label supplied by the receiving Mac.
nonisolated struct SyncSource: Sendable, Equatable {
    enum Device: String, Sendable {
        case mac = "Deck macOS"
        case phone = "Deck iOS"
        case tablet = "Deck iPadOS"
    }

    let name: String
    let path: String

    /// Keep a stable marker on disk. Earlier builds stored the location of Deck.app.
    static let devicePath = "deck-sync://device"
    static func isDevicePath(_ path: String) -> Bool {
        path == devicePath || path.hasSuffix("/Deck.app") || path.hasSuffix("/Deck Beta.app") || path == Bundle.main.bundlePath
    }

    var isDeviceLabel: Bool { Device(rawValue: name) != nil && Self.isDevicePath(path) }
    var displayPath: String { isDeviceLabel ? Bundle.main.bundlePath : path }
    var canReplace: Bool { (name.isEmpty && path.isEmpty) || isDeviceLabel }
}

/// The row that the history has for a clip.
nonisolated struct HistoryRowState: Sendable, Equatable {
    let id: Int64
    let timestamp: Int64
    let title: String
    let tagId: Int
    let isTemporary: Bool
    let isFile: Bool
    let isImage: Bool
    /// The text found in a picture. Empty for other clips.
    let recognized: String
    var hasArchive = false
    var source: SyncSource?
    /// The content field whose original was installed in this row.
    var originalVersion: String?
}

/// New values for a row. Nil leaves a value as it is.
nonisolated struct SyncRowUpdate: Sendable, Equatable {
    var timestamp: Int64?
    var title: String?
    var tagId: Int?
    var text: String?
    /// The archive of other representations, which can come later than the clip.
    var archive: Data?
    var source: SyncSource?

    var isEmpty: Bool { self == SyncRowUpdate() }
}

/// What has to happen to the history for one clip. Applying a step twice gives the same history.
nonisolated enum SyncStep: Sendable, Equatable {
    case nothing
    case insert
    case update(SyncRowUpdate)
    case replace(SyncRowUpdate, original: String)
    case delete
    /// The clip was used here after it was deleted elsewhere, so other devices get it back.
    case giveBack
    /// Something that the clip needs is not here yet.
    case wait

    /// - Parameter oldest: History that is older and has no tag is not kept on this Mac.
    init(for clip: RemoteClip, row: HistoryRowState?, oldest: Int64?) {
        if let row, HistoryRecord.staysHere(isTemporary: row.isTemporary, tagId: row.tagId) {
            self = .nothing
            return
        }
        switch clip.life {
        case .deleted(let date):
            guard let row else { self = .nothing; return }
            self = date.map { row.timestamp <= $0 } ?? true ? .delete : .giveBack
        case .alive:
            guard let row else {
                self = Self.arrival(of: clip, oldest: oldest)
                return
            }
            guard clip.tag != .unknown else { self = .wait; return }
            var update = SyncRowUpdate(clip, changing: row)
            if clip.isKnownKind, let version = clip.requiredOriginal, version != row.originalVersion {
                // The new content supplies its own search text.
                update.text = nil
                self = .replace(update, original: version)
            } else {
                self = update.isEmpty ? .nothing : .update(update)
            }
        }
    }

    private static func arrival(of clip: RemoteClip, oldest: Int64?) -> SyncStep {
        guard clip.isKnownKind else { return .nothing }
        switch clip.tag {
        case .unknown: return .wait
        case .local: return .insert
        case .never, .none: return clip.used < oldest ?? .min ? .nothing : .insert
        }
    }
}

extension SyncRowUpdate {
    nonisolated init(_ clip: RemoteClip, changing row: HistoryRowState) {
        if clip.used > row.timestamp { timestamp = clip.used }
        if let title = clip.title, title != row.title { self.title = title }
        switch clip.tag {
        case .local(let id) where id != row.tagId: tagId = id
        case .none where row.tagId != -1: tagId = -1
        default: break
        }
        if row.isImage, !row.isFile, !clip.recognized.isEmpty, clip.recognized != row.recognized { text = clip.recognized }
    }
}
