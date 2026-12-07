// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct GetClipboardStats: AppIntent {
    nonisolated static let title: LocalizedStringResource = "获取剪贴板统计"
    nonisolated static let description = IntentDescription("获取剪贴板使用统计信息")

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let total = await DeckDataStore.shared.getCount(typeFilter: nil)
        let textCount = await DeckDataStore.shared.getCount(typeFilter: ["text", "code"])
        let imageCount = await DeckDataStore.shared.getCount(typeFilter: ["image"])
        let fileCount = await DeckDataStore.shared.getCount(typeFilter: ["file"])
        let urlCount = await DeckDataStore.shared.getCount(typeFilter: ["url"])

        let stats = """
        剪贴板统计
        总计: \(total) 条
        文本: \(textCount) 条
        图片: \(imageCount) 条
        文件: \(fileCount) 条
        链接: \(urlCount) 条
        """

        return .result(value: stats)
    }
}
