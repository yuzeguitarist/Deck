// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct OCRFromClipboard: AppIntent {
    nonisolated static let title: LocalizedStringResource = "OCR 识别图片"
    nonisolated static let description = IntentDescription("对剪贴板中最近的图片进行文字识别")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        try await AppIntentSecurityGate.requireAccess()
        let items = await DeckDataStore.shared.fetchRecent(count: 1, typeFilter: ["image"])
        guard let item = items.first else {
            return .result(value: String(localized: "找不到图片。"))
        }

        if !item.searchText.isEmpty && item.searchText != "图片" {
            return .result(value: item.searchText)
        }

        guard let imageData = item.resolvedData() else {
            return .result(value: String(localized: "无法读取图片数据。"))
        }

        let ocrResult: String = await withCheckedContinuation { continuation in
            OCRService.shared.recognizeText(from: imageData) { result in
                if let text = result, !text.isEmpty {
                    continuation.resume(returning: text)
                } else {
                    continuation.resume(returning: String(localized: "无法识别图片中的文字。"))
                }
            }
        }

        return .result(value: ocrResult)
    }
}
