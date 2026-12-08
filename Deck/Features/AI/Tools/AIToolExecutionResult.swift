// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

struct AIToolExecutionResult: Sendable {
    var toolCall: AIToolCall
    var outputText: String

    /// What a model reads back: the structured result when there is one, else the text.
    nonisolated var modelText: String {
        toolCall.resultText ?? outputText
    }

    /// Whether the call was refused or reported failure.
    nonisolated var failed: Bool {
        toolCall.approved == false || toolCall.result?.objectValue?["ok"] == .bool(false)
    }
}
