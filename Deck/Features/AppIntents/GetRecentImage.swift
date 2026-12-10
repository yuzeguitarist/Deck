// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents
import UniformTypeIdentifiers

struct GetRecentImage: AppIntent {
    nonisolated static let title: LocalizedStringResource = "获取最近的图片"
    nonisolated static let description = IntentDescription("获取最近复制的图片")
    
    @MainActor
    func perform() async throws -> some ReturnsValue<IntentFile?> {
        try await AppIntentSecurityGate.requireAccess()
        let items = await DeckDataStore.shared.fetchRecent(count: 1, typeFilter: ["image"])
        guard let item = items.first else {
            return .result(value: nil)
        }
        
        let imageData = item.resolvedData() ?? item.data
        let file = IntentFile(data: imageData, filename: "clipboard_image.png", type: UTType.png)
        return .result(value: file)
    }
}
