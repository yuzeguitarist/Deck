// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation

extension HistoryLink {
    private struct Tags: Sendable, Equatable {
        /// The person's tags in the order in which they are shown.
        let tags: [LocalTag]
        let identities: TagIdentities
    }

    /// Brings the tags of this Mac and those of the replica together.
    func reconcileTags() async throws {
        for _ in 0..<5 {
            let documents = try await replica.documents(.tag)
            let remote = documents.compactMap { key, document in
                Tag(id: key.id, document).map { SyncedTag(id: $0.id, name: $0.name, color: $0.color, position: $0.position) }
            }
            let deleted = Set(try await replica.goneIDs(.tag) + documents.filter { !$0.1.isAlive }.map(\.0.id))
            guard let before = await Self.tags() else { return }

            var identities = before.identities
            let outcome = identities.reconcile(local: before.tags, remote: remote, deleted: deleted)
            if !outcome.write.isEmpty || !outcome.delete.isEmpty {
                try await replica.edit { editor in
                    for tag in outcome.write { try editor.write(Tag(id: tag.id, name: tag.name, color: tag.color, position: tag.position)) }
                    for id in outcome.delete { try editor.delete(DocumentKey(.tag, id)) }
                }
            }
            try checkWritten()
            identities.forgetRemoved(identities.removed)
            // The person may have changed a tag meanwhile.
            if await Self.save(outcome, identities, replacing: before) { return }
        }
    }

    /// Nil while the person is moving a tag.
    @MainActor private static func tags() -> Tags? {
        guard !DeckViewModel.shared.isTagReordering else { return nil }
        let tags = DeckUserDefaults.userTags
        let places = Dictionary(DeckUserDefaults.tagDisplayOrder.enumerated().map { ($0.element, $0.offset) }) { first, _ in first }
        let sorted = tags.enumerated().sorted {
            (places[$0.element.id] ?? .max, $0.offset) < (places[$1.element.id] ?? .max, $1.offset)
        }
        return Tags(
            tags: sorted.map { LocalTag(id: $0.element.id, name: $0.element.name, color: $0.element.colorIndex) },
            identities: DeckUserDefaults.tagIdentities)
    }

    @MainActor private static func save(_ outcome: TagIdentities.Outcome, _ identities: TagIdentities, replacing before: Tags) -> Bool {
        guard tags() == before else { return false }
        if identities != before.identities { DeckUserDefaults.tagIdentities = identities }
        guard outcome.local != before.tags || !outcome.cleared.isEmpty else { return true }

        DeckUserDefaults.userTags = outcome.local.map { DeckTag(id: $0.id, name: $0.name, colorIndex: $0.color, isSystem: false) }
        DeckUserDefaults.tagDisplayOrder = TagIdentities.arranging(
            outcome.local.map(\.id), in: DeckUserDefaults.tagDisplayOrder, fixed: Set(DeckTag.systemTags.map(\.id)))
        let panel = DeckViewModel.shared
        panel.reloadTags()
        for tag in outcome.cleared {
            DeckDataStore.shared.removeTagFromItems(tag)
            if panel.selectedTagId == tag, let first = panel.tags.first { panel.selectTag(first) }
        }
        return true
    }
}
