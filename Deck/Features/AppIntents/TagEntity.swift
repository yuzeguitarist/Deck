// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct TagEntity: AppEntity {
    nonisolated static let typeDisplayRepresentation: TypeDisplayRepresentation = "标签"
    nonisolated static let defaultQuery = TagQuery()

    var id: String
    var tagId: Int
    var name: String
    var isSystem: Bool

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: LocalizedStringResource(stringLiteral: name))
    }

    init(from tag: DeckTag) {
        self.id = String(tag.id)
        self.tagId = tag.id
        self.name = tag.name
        self.isSystem = tag.isSystem
    }
}

struct TagQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [TagEntity] {
        let ids = Set(identifiers.compactMap { Int($0) })
        let allTags = await MainActor.run { DeckTag.systemTags + DeckUserDefaults.userTags }
        return allTags.filter { ids.contains($0.id) }.map { TagEntity(from: $0) }
    }

    func suggestedEntities() async throws -> [TagEntity] {
        let allTags = await MainActor.run { DeckTag.systemTags + DeckUserDefaults.userTags }
        return allTags.map { TagEntity(from: $0) }
    }
}
