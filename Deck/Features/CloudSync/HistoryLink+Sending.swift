// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation
import ImageIO
import UniformTypeIdentifiers

// From the history to the replica.
extension HistoryLink {
    private static let outboxBatch = 200
    private static let historyBatch = 20

    func sendOutbox() async throws {
        while true {
            guard !isStopped else { throw CancellationError() }
            let rows = try await store.syncOutbox(limit: Self.outboxBatch)
            guard let last = rows.last else { return }
            if let clearing = SyncOutboxEntry.clearing(in: rows) { try await deleteClipsMissingFromHistory(clearedAt: clearing) }
            let entries = SyncOutboxEntry.folding(rows.filter { $0.operation != .clear })
            let records = Dictionary(try await store.historyRecords(entries.map(\.uniqueId)).map { ($0.uniqueId, $0) }) { first, _ in first }

            var edits: [ClipEdit] = []
            var deleted: [DocumentKey] = []
            let identities = await MainActor.run { DeckUserDefaults.tagIdentities }
            for entry in entries {
                guard let record = records[entry.uniqueId] else {
                    // Without a delete it was upkeep that took the row. A delete of a clip that had
                    // become private is not recorded, but other devices may still have the clip.
                    if !entry.operations.isDisjoint(with: [.delete, .share]) { deleted.append(DocumentKey(.clip, entry.uniqueId)) }
                    continue
                }
                guard record.canLeave else {
                    // The clip became temporary or sensitive, so other devices lose it.
                    if entry.operations.contains(.share) { deleted.append(record.key) }
                    continue
                }
                let isKnown = try await replica.document(record.key)?.isAlive ?? false
                let needsContent = !isKnown || !entry.operations.isDisjoint(with: [.copy, .share])
                edits.append(try await edit(record, tag: identities.global(for: record.tagId), withContent: needsContent, .operations(entry.operations)))
            }
            try await write(edits, deleted: deleted)
            try checkWritten()
            try await store.removeSyncOutbox(through: last.sequence)
        }
    }

    /// Gives the replica the next part of the history, newest first. Returns false at its end.
    func readHistory() async throws -> Bool {
        let (records, next) = try await store.historyRecords(before: readUntil, limit: Self.historyBatch)
        let identities = await MainActor.run { DeckUserDefaults.tagIdentities }
        var edits: [ClipEdit] = []
        for record in records where record.canLeave && !record.uniqueId.isEmpty {
            let isKnown = try await replica.document(record.key)?.isAlive ?? false
            edits.append(try await edit(record, tag: identities.global(for: record.tagId), withContent: !isKnown, .firstReading))
        }
        try await write(edits, deleted: [])
        readUntil = next
        if next != nil { return true }
        try checkWritten()
        try await store.completeSync(with: identity)
        return false
    }

    private func edit(_ record: HistoryRecord, tag: String?, withContent: Bool, _ reason: ClipEdit.Reason) async throws -> ClipEdit {
        let clip = withContent ? try await Clip(record, tag: tag, device: device, source: source) : nil
        var edit = ClipEdit(record: record, tag: tag, clip: clip, reason: reason)
        if let app = clip?.content.app, !app.bundleID.isEmpty {
            edit.sourceIcon = await sourceIcon(at: record.appPath, bundleID: app.bundleID)
        }
        return edit
    }

    /// One existing clip per bundle can supply the icon for this Mac's older copies on the phone.
    func restoreSourceIcons() async throws -> Bool {
        var seen = Set<String>()
        var changed = false
        var candidates = try await store.latestIconSources()
        while let source = candidates.popLast() {
            try checkWritten()
            let key = DocumentKey(.clip, source.id)
            guard let document = try await replica.document(key),
                  let stamp = document.field(Clip.Field.content)?.stamp, stamp.device == replica.device,
                  let clip = Clip(id: source.id, document), clip.content.device == device,
                  let app = clip.content.app, !app.bundleID.isEmpty,
                  Bundle(path: source.path)?.bundleIdentifier == app.bundleID else {
                if let older = try await store.olderIconSource(than: source) { candidates.append(older) }
                continue
            }
            guard seen.insert(app.bundleID).inserted, !ClipEdit.hasIcon(document, for: stamp),
                  let icon = await sourceIcon(at: source.path, bundleID: app.bundleID),
                  try await store.stillSharesIcon(source) else { continue }
            try checkWritten()
            let previous = document.field(ClipEdit.sourceIconField)?.stamp
            let changes = try await replica.edit { editor in
                let latest = try editor.document(key)
                guard latest.field(Clip.Field.content)?.stamp == stamp,
                      latest.field(ClipEdit.sourceIconField)?.stamp == previous else { return }
                try editor.set(key, ClipEdit.sourceIconField, to: ClipEdit.iconHeader(stamp) + icon)
            }
            if !changes.isEmpty { changed = true }
        }
        return changed
    }

    // Send only the small raster, never the path of the source application.
    private func sourceIcon(at path: String, bundleID: String) async -> Data? {
        guard path.hasPrefix("/"), path.hasSuffix(".app"), let bundle = Bundle(path: path),
              bundle.bundleIdentifier == bundleID, bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        if let cached = sourceIcons[path] { return cached }
        let side = 36
        guard let image = await IconCache.shared.loadCGImage(forFile: path),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let png = NSMutableData()
        guard let raster = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, raster, nil)
        guard CGImageDestinationFinalize(destination), png.length <= 6_144 else { return nil }
        if sourceIcons.count >= 64 { sourceIcons.removeAll(keepingCapacity: true) }
        sourceIcons[path] = png as Data
        return png as Data
    }

    private func write(_ edits: [ClipEdit], deleted: [DocumentKey]) async throws {
        guard !edits.isEmpty || !deleted.isEmpty else { return }
        try await replica.edit { editor in
            for edit in edits { try edit.apply(to: &editor) }
            for key in deleted { try editor.delete(key) }
        }
    }
}
