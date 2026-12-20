// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A clip of the history that the replica has to hear of.
nonisolated struct ClipEdit: Sendable {
    enum Reason: Sendable {
        case operations(Set<SyncOperation>)
        /// The replica gets all of the history for the first time.
        case firstReading
    }

    let record: HistoryRecord
    let tag: String?
    /// With its content. Nil when the replica needs only values from the record.
    let clip: Clip?
    let reason: Reason
    var sourceIcon: Data?
    // Optional field. Old writers keep it even when the source changes, so stamp it with
    // the content it belongs to. See DeckSync/Spec/SourceIcon.tla.
    static let sourceIconField: UInt8 = 6

    /// Doing it again changes nothing that matters, so it may be repeated after a crash.
    func apply(to editor: inout Replica.Editor) throws {
        let document = try editor.document(record.key)
        guard document.isAlive else {
            if isWanted(after: document), let clip {
                try editor.write(clip, copied: true)
                try writeIcon(&editor)
            }
            return
        }
        switch reason {
        case .firstReading:
            try fill(document, &editor)
            try use(document, &editor)
        case .operations(let operations):
            if !operations.isDisjoint(with: [.copy, .share]), let clip {
                try editor.set(record.key, Clip.Field.content, to: clip.content.encoded(), again: true)
                try writeIcon(&editor)
                try fill(document, &editor)
            }
            if !operations.isDisjoint(with: [.copy, .share, .use]) { try use(document, &editor) }
            if operations.contains(.title) { try editor.rename(record.key, to: record.title) }
            if operations.contains(.tag) { try editor.move(record.key, to: tag) }
            if operations.contains(.text), !record.recognized.isEmpty { try recognize(&editor) }
        }
    }

    private func writeIcon(_ editor: inout Replica.Editor) throws {
        let document = try editor.document(record.key)
        guard let sourceIcon, let stamp = document.field(Clip.Field.content)?.stamp else {
            if document[Self.sourceIconField]?.isEmpty == false { try editor.set(record.key, Self.sourceIconField, to: Data()) }
            return
        }
        try editor.set(record.key, Self.sourceIconField, to: Self.iconHeader(stamp) + sourceIcon)
    }

    static func iconHeader(_ stamp: Stamp) -> Data {
        Data("\(stamp.time)-\(stamp.device)\n".utf8)
    }

    // Match the phone's size and format checks. A stale or broken field cannot seed other clips.
    static func hasIcon(_ document: Document, for stamp: Stamp) -> Bool {
        let header = iconHeader(stamp)
        guard let data = document[sourceIconField], data.count <= header.count + 6_144, data.starts(with: header),
              let source = CGImageSourceCreateWithData(data.dropFirst(header.count) as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, (1...64).contains(width),
              info[kCGImagePropertyPixelHeight] as? Int == width else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil
    }

    /// Whether the clip lives although the replica has no such clip or a deleted one.
    private func isWanted(after document: Document) -> Bool {
        if document.isEmpty { return true }
        if case .operations(let operations) = reason, !operations.isDisjoint(with: [.copy, .share]) { return true }
        return record.timestamp > Int64(document.floor.milliseconds / 1000)
    }

    private func fill(_ document: Document, _ editor: inout Replica.Editor) throws {
        func isFree(_ field: UInt8) -> Bool { document[field]?.isEmpty ?? true }
        if isFree(Clip.Field.title), !record.title.isEmpty { try editor.rename(record.key, to: record.title) }
        if isFree(Clip.Field.tag), tag != nil { try editor.move(record.key, to: tag) }
        if isFree(Clip.Field.recognized), !record.recognized.isEmpty { try recognize(&editor) }
    }

    /// Another device may have used it later, which this Mac does not know yet.
    private func use(_ document: Document, _ editor: inout Replica.Editor) throws {
        let known = Clip(id: record.uniqueId, document).map { Int64($0.used.timeIntervalSince1970) } ?? 0
        guard record.timestamp > known else { return }
        try editor.use(record.key, at: Date(timeIntervalSince1970: TimeInterval(record.timestamp)))
    }

    private func recognize(_ editor: inout Replica.Editor) throws {
        try editor.set(record.key, Clip.Field.recognized, to: Data(record.recognized.utf8))
    }
}
