// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct GetRecentURLs: AppIntent {
    nonisolated static let title: LocalizedStringResource = "获取最近的链接"
    nonisolated static let description = IntentDescription("获取最近复制的 URL 链接")
    
    @Parameter(title: "数量", default: 5)
    var count: Int
    
    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("获取最近 \(\.$count) 条链接")
    }
    
    func perform() async throws -> some ReturnsValue<[String]> {
        try await AppIntentSecurityGate.requireAccess()
        let items = await DeckDataStore.shared.fetchRecent(count: count, typeFilter: ["url"])
        let urls = await MainActor.run {
            items.compactMap { item -> String? in
                if let urlString = String(data: item.data, encoding: .utf8) {
                    return urlString
                }
                return item.searchText
            }
        }
        return .result(value: urls)
    }
}
