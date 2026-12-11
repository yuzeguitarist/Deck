// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct DeleteClipboardItem: AppIntent {
    nonisolated static let title: LocalizedStringResource = "删除剪贴板记录"
    nonisolated static let description = IntentDescription("删除指定的剪贴板历史记录")

    @Parameter(title: "剪贴板项目")
    var item: ClipboardItemEntity

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("删除 \(\.$item)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        try await AppIntentSecurityGate.requireAccess(
            reason: NSLocalizedString("验证身份以允许快捷指令删除剪贴板记录", comment: "App Intent delete auth reason")
        )
        await DeckDataStore.shared.deleteItemById(id: item.itemId)
        return .result(value: String(localized: "已删除记录。"))
    }
}
