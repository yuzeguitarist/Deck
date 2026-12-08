// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct PasteFromHistory: AppIntent {
    nonisolated static let title: LocalizedStringResource = "粘贴历史记录"
    nonisolated static let description = IntentDescription("将历史记录中的内容粘贴到当前应用")

    @Parameter(title: "剪贴板项目")
    var item: ClipboardItemEntity

    @Parameter(title: "纯文本模式", default: false)
    var asPlainText: Bool

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("粘贴 \(\.$item)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let items = await DeckDataStore.shared.fetchItems(ids: [item.itemId])
        guard let clipboardItem = items.first else {
            return .result(value: String(localized: "找不到此记录。"))
        }

        await MainActor.run {
            _ = ClipboardService.shared.paste(clipboardItem, asPlainText: asPlainText)
        }

        return .result(value: String(localized: "已复制到剪贴板：\(String(item.content.prefix(30)))"))
    }
}
