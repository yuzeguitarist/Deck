// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct GetRecentClipboardItems: AppIntent {
    nonisolated static let title: LocalizedStringResource = "获取最近的剪贴板记录"
    nonisolated static let description = IntentDescription("获取最近复制的内容")
    
    @Parameter(title: "数量", default: 5)
    var count: Int
    
    @Parameter(title: "类型")
    var itemType: ClipboardTypeOption?
    
    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("获取最近 \(\.$count) 条 \(\.$itemType) 记录")
    }
    
    func perform() async throws -> some ReturnsValue<[ClipboardItemEntity]> {
        try await AppIntentSecurityGate.requireAccess()
        let typeFilter = itemType?.toItemTypes()
        let items = await DeckDataStore.shared.fetchRecent(count: count, typeFilter: typeFilter)
        let entities = await MainActor.run {
            items.map { ClipboardItemEntity(from: $0) }
        }
        return .result(value: entities)
    }
}
