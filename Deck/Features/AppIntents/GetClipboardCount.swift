// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct GetClipboardCount: AppIntent {
    nonisolated static let title: LocalizedStringResource = "获取剪贴板数量"
    nonisolated static let description = IntentDescription("获取当前保存的剪贴板记录数量")
    
    @Parameter(title: "类型")
    var itemType: ClipboardTypeOption?
    
    func perform() async throws -> some ReturnsValue<Int> {
        try await AppIntentSecurityGate.requireAccess()
        let count = await DeckDataStore.shared.getCount(typeFilter: itemType?.toItemTypes())
        return .result(value: count)
    }
}
