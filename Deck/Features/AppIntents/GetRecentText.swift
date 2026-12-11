// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct GetRecentText: AppIntent {
    nonisolated static let title: LocalizedStringResource = "获取最近的文本"
    nonisolated static let description = IntentDescription("获取最近复制的文本内容")
    
    @Parameter(title: "数量", default: 1)
    var count: Int
    
    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("获取最近 \(\.$count) 条文本")
    }
    
    func perform() async throws -> some ReturnsValue<[String]> {
        try await AppIntentSecurityGate.requireAccess()
        let items = await DeckDataStore.shared.fetchRecent(count: count, typeFilter: ["text", "code"])
        let texts = await MainActor.run {
            items.map { $0.searchText }
        }
        return .result(value: texts)
    }
}
