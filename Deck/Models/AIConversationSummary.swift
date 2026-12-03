// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated struct AIConversationCursor: Codable, Sendable, Equatable {
    var updatedAt: Date
    var id: UUID
}

nonisolated struct AIConversationSummary: Codable, Sendable, Identifiable, Equatable {
    var id: UUID
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var provider: AIProviderType
    var model: String
    var messageCount: Int
    var lastSnippet: String
    var searchText: String
}

nonisolated struct AIConversationPage: Sendable, Equatable {
    var items: [AIConversationSummary]
    var nextCursor: AIConversationCursor?
    var hasMore: Bool
}
