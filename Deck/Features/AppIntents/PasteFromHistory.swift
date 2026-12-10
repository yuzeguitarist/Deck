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
        try await AppIntentSecurityGate.requireAccess(
            reason: NSLocalizedString("验证身份以允许快捷指令粘贴剪贴板记录", comment: "App Intent paste auth reason")
        )
        let items = await DeckDataStore.shared.fetchItems(ids: [item.itemId])
        guard let clipboardItem = items.first else {
            return .result(value: String(localized: "找不到此记录。"))
        }

        let copied = await MainActor.run {
            ClipboardService.shared.paste(clipboardItem, asPlainText: asPlainText)
        }
        guard copied else {
            return .result(value: String(localized: "无法复制到剪贴板。"))
        }

        let isSecure = await MainActor.run { DeckUserDefaults.securityModeEnabled }
        if isSecure {
            return .result(value: String(localized: "已复制到剪贴板。"))
        }
        return .result(value: String(localized: "已复制到剪贴板：\(String(item.content.prefix(30)))"))
    }
}
