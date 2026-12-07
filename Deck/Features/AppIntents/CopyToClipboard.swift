// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppIntents
import AppKit

struct CopyToClipboard: AppIntent {
    nonisolated static let title: LocalizedStringResource = "复制到剪贴板"
    nonisolated static let description = IntentDescription("将文本复制到系统剪贴板")
    
    @Parameter(title: "文本")
    var text: String
    
    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("复制 \(\.$text) 到剪贴板")
    }
    
    func perform() async throws -> some IntentResult {
        await MainActor.run {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        return .result()
    }
}
