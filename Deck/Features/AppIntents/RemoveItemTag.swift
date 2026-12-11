// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct RemoveItemTag: AppIntent {
    nonisolated static let title: LocalizedStringResource = "移除标签"
    nonisolated static let description = IntentDescription("移除剪贴板项目的标签")

    @Parameter(title: "剪贴板项目")
    var item: ClipboardItemEntity

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("移除 \(\.$item) 的标签")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        try await AppIntentSecurityGate.requireAccess()
        await DeckDataStore.shared.updateItemTagById(id: item.itemId, tagId: -1)
        return .result(value: String(localized: "已移除标签。"))
    }
}
