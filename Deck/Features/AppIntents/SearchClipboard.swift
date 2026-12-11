// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct SearchClipboard: AppIntent {
    nonisolated static let title: LocalizedStringResource = "搜索剪贴板历史"
    nonisolated static let description = IntentDescription("通过关键词搜索剪贴板历史记录")
    
    @Parameter(title: "关键词")
    var keyword: String
    
    @Parameter(title: "数量", default: 10)
    var count: Int
    
    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("搜索包含 \(\.$keyword) 的记录，最多 \(\.$count) 条")
    }
    
    func perform() async throws -> some ReturnsValue<[ClipboardItemEntity]> {
        try await AppIntentSecurityGate.requireAccess()
        let items = await DeckDataStore.shared.searchItems(keyword: keyword, limit: count)
        let entities = await MainActor.run {
            items.map { ClipboardItemEntity(from: $0) }
        }
        return .result(value: entities)
    }
}
