// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct GetClipboardStats: AppIntent {
    nonisolated static let title: LocalizedStringResource = "获取剪贴板统计"
    nonisolated static let description = IntentDescription("获取剪贴板使用统计信息")

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        try await AppIntentSecurityGate.requireAccess()
        let total = await DeckDataStore.shared.getCount(typeFilter: nil)
        let textCount = await DeckDataStore.shared.getCount(typeFilter: ["text", "code"])
        let imageCount = await DeckDataStore.shared.getCount(typeFilter: ["image"])
        let fileCount = await DeckDataStore.shared.getCount(typeFilter: ["file"])
        let urlCount = await DeckDataStore.shared.getCount(typeFilter: ["url"])

        let stats = [
            String(localized: "剪贴板统计"),
            String(localized: "总计：\(total)"),
            String(localized: "文本：\(textCount)"),
            String(localized: "图片：\(imageCount)"),
            String(localized: "文件：\(fileCount)"),
            String(localized: "链接：\(urlCount)")
        ].joined(separator: "\n")

        return .result(value: stats)
    }
}
