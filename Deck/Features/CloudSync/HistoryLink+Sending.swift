// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation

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
        return ClipEdit(record: record, tag: tag, clip: clip, reason: reason)
    }

    private func write(_ edits: [ClipEdit], deleted: [DocumentKey]) async throws {
        guard !edits.isEmpty || !deleted.isEmpty else { return }
        try await replica.edit { editor in
            for edit in edits { try edit.apply(to: &editor) }
            for key in deleted { try editor.delete(key) }
        }
    }
}
