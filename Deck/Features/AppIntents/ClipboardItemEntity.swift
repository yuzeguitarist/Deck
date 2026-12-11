// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct ClipboardItemEntity: AppEntity {
    nonisolated static let typeDisplayRepresentation: TypeDisplayRepresentation = "剪贴板项目"
    nonisolated static let defaultQuery = ClipboardItemQuery()
    
    var id: String  // Use String instead of Int64 for EntityIdentifierConvertible
    var itemId: Int64
    var content: String
    var customTitle: String?
    var type: String
    var appName: String
    var timestamp: Date
    
    var displayRepresentation: DisplayRepresentation {
        let title = customTitle ?? String(content.prefix(50))
        let subtitle = "\(appName) · \(type)"
        return DisplayRepresentation(title: LocalizedStringResource(stringLiteral: title),
                                    subtitle: LocalizedStringResource(stringLiteral: subtitle))
    }
    
    @MainActor
    init(from item: ClipboardItem) {
        let itemId = item.id ?? 0
        self.id = String(itemId)
        self.itemId = itemId
        self.content = item.searchText
        self.customTitle = item.displayTitle
        self.type = item.itemType.displayName
        self.appName = item.appName
        self.timestamp = Date(timeIntervalSince1970: TimeInterval(item.timestamp))
    }
}

struct ClipboardItemQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [ClipboardItemEntity] {
        try await AppIntentSecurityGate.requireAccess()
        let ids = identifiers.compactMap { Int64($0) }
        let items = await DeckDataStore.shared.fetchItems(ids: ids)
        return await MainActor.run {
            items.map { ClipboardItemEntity(from: $0) }
        }
    }
    
    func suggestedEntities() async throws -> [ClipboardItemEntity] {
        let canExpose = await MainActor.run { AppIntentSecurityGate.canExposeSuggestions }
        guard canExpose else { return [] }
        let items = await DeckDataStore.shared.fetchRecent(count: 10)
        return await MainActor.run {
            // Revalidate immediately before returning so an auth expiry or Security Mode toggle
            // during the async fetch can never expose protected clipboard suggestions.
            guard AppIntentSecurityGate.canExposeSuggestions else { return [] }
            return items.map { ClipboardItemEntity(from: $0) }
        }
    }
}
