// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents

struct ClearClipboardHistory: AppIntent {
    nonisolated static let title: LocalizedStringResource = "清空剪贴板历史"
    nonisolated static let description = IntentDescription("清空所有剪贴板历史记录（需要确认）")
    
    @Parameter(title: "确认清空", default: false)
    var confirm: Bool
    
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard confirm else {
            return .result(value: String(localized: "若要清空，请先开启“确认清空”。"))
        }
        try await AppIntentSecurityGate.requireAccess(
            reason: NSLocalizedString("验证身份以允许快捷指令清空剪贴板历史", comment: "App Intent clear auth reason")
        )
        
        await DeckDataStore.shared.clearAll()
        return .result(value: String(localized: "已清空剪贴板历史。"))
    }
}
