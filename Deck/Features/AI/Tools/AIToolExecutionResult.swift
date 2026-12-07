// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

struct AIToolExecutionResult: Sendable {
    var toolCall: AIToolCall
    var outputText: String

    /// What a model reads back: the structured result as JSON when there is one, else the text.
    nonisolated var modelText: String {
        guard let result = toolCall.result else { return outputText }
        switch result {
        case .string(let value):
            return value
        case .number(let value):
            return value.rounded() == value && abs(value) < 1e15 ? String(Int(value)) : String(value)
        case .bool(let value):
            return value ? "true" : "false"
        case .null:
            return "null"
        case .object, .array:
            let object = result.foundationObject
            guard JSONSerialization.isValidJSONObject(object),
                  let data = try? JSONSerialization.data(withJSONObject: object),
                  let text = String(data: data, encoding: .utf8) else { return outputText }
            return text
        }
    }

    /// Whether the call was refused or reported failure.
    nonisolated var failed: Bool {
        toolCall.approved == false || toolCall.result?.objectValue?["ok"] == .bool(false)
    }
}
