// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct DeckShortcuts: AppShortcutsProvider {
    nonisolated static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: GetRecentText(),
            phrases: [
                "用 \(.applicationName) 获取最近的文本",
                "用 \(.applicationName) 获取文本",
                "\(.applicationName) 最近的文本"
            ],
            shortTitle: "获取文本",
            systemImageName: "doc.text"
        )
        
        AppShortcut(
            intent: GetRecentURLs(),
            phrases: [
                "用 \(.applicationName) 获取最近的链接",
                "用 \(.applicationName) 获取链接",
                "\(.applicationName) 最近的链接"
            ],
            shortTitle: "获取链接",
            systemImageName: "link"
        )
        
        AppShortcut(
            intent: GetRecentImage(),
            phrases: [
                "用 \(.applicationName) 获取最近的图片",
                "用 \(.applicationName) 获取图片",
                "\(.applicationName) 最近的图片"
            ],
            shortTitle: "获取图片",
            systemImageName: "photo"
        )
        
        AppShortcut(
            intent: SearchClipboard(),
            phrases: [
                "用 \(.applicationName) 搜索剪贴板",
                "用 \(.applicationName) 搜索",
                "在 \(.applicationName) 中查找"
            ],
            shortTitle: "搜索",
            systemImageName: "magnifyingglass"
        )

        AppShortcut(
            intent: ToggleClipboardMonitoring(),
            phrases: [
                "用 \(.applicationName) 暂停记录",
                "暂停 \(.applicationName)",
                "\(.applicationName) 暂停",
                "用 \(.applicationName) 恢复记录",
                "恢复 \(.applicationName)"
            ],
            shortTitle: "暂停/恢复",
            systemImageName: "pause.circle"
        )

        AppShortcut(
            intent: OCRFromClipboard(),
            phrases: [
                "用 \(.applicationName) 识别图片",
                "\(.applicationName) OCR",
                "用 \(.applicationName) 识别剪贴板图片"
            ],
            shortTitle: "OCR 识别",
            systemImageName: "text.viewfinder"
        )

        AppShortcut(
            intent: GetClipboardStats(),
            phrases: [
                "用 \(.applicationName) 查看统计",
                "\(.applicationName) 统计信息",
                "查看 \(.applicationName) 有多少条记录"
            ],
            shortTitle: "统计",
            systemImageName: "chart.bar"
        )
    }
}
