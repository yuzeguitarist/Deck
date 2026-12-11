// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct SetItemTag: AppIntent {
    nonisolated static let title: LocalizedStringResource = "设置标签"
    nonisolated static let description = IntentDescription("为剪贴板项目设置标签")

    @Parameter(title: "剪贴板项目")
    var item: ClipboardItemEntity

    @Parameter(title: "标签")
    var tag: TagEntity

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("将 \(\.$item) 设置为 \(\.$tag)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        try await AppIntentSecurityGate.requireAccess()
        await DeckDataStore.shared.updateItemTagById(id: item.itemId, tagId: tag.tagId)
        return .result(value: String(localized: "已设置标签“\(tag.name)”。"))
    }
}
