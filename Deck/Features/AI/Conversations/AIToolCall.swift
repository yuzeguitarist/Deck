// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated struct AIToolCall: Codable, Sendable, Identifiable, Equatable {
    var id: String
    var tool: String
    var parameters: [String: AIJSONValue]
    var result: AIJSONValue?
    var approved: Bool?
    var timestamp: Date

    init(
        id: String = UUID().uuidString,
        tool: String,
        parameters: [String: AIJSONValue],
        result: AIJSONValue? = nil,
        approved: Bool? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.tool = tool
        self.parameters = parameters
        self.result = result
        self.approved = approved
        self.timestamp = timestamp
    }

    static func parseOpenAIArguments(_ raw: String) -> [String: AIJSONValue] {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else {
            return [:]
        }
        return dict.mapValues { AIJSONValue.from(any: $0) }
    }
}
