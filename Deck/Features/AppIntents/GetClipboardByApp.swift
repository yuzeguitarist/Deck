// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct GetClipboardByApp: AppIntent {
    nonisolated static let title: LocalizedStringResource = "按应用获取剪贴板"
    nonisolated static let description = IntentDescription("获取来自特定应用的剪贴板记录")

    @Parameter(title: "应用名称")
    var appName: String

    @Parameter(title: "数量", default: 10)
    var count: Int

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("获取来自 \(\.$appName) 的最近 \(\.$count) 条记录")
    }

    func perform() async throws -> some ReturnsValue<[ClipboardItemEntity]> {
        try await AppIntentSecurityGate.requireAccess()
        let items = await DeckDataStore.shared.fetchByApp(appName: appName, limit: count)
        let entities = await MainActor.run {
            items.map { ClipboardItemEntity(from: $0) }
        }
        return .result(value: entities)
    }
}
