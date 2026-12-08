// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Maps common mistakes in parameter names, such as `content` for `text`, to the declared names, which saves a round
/// trip.
nonisolated enum AIToolArguments {
    /// Other names for a parameter.
    private static let others: [String: [String]] = [
        "item_ids": ["item_id", "ids", "id", "clip_ids", "items"], "item_id": ["item_ids", "id", "clip_id"],
        "text": ["content", "input", "value", "body"], "input": ["text", "content"], "content": ["text"],
        "query": ["q", "search", "keyword", "keywords", "text", "words"], "url": ["link", "address", "uri"], "code": ["script", "javascript", "js"],
        "texts": ["items", "values"], "rule_id": ["id", "rule", "rule_name", "name"], "rule_name": ["name", "title"], "plugin_id": ["id", "plugin", "name"],
        "operation": ["transform", "type", "action"], "path": ["file", "folder", "directory"], "find": ["pattern", "text", "query"],
        "memory": ["text", "content", "fact"], "skill_id": ["id", "skill", "name"], "tag": ["tags", "tag_name"], "title": ["name"], "num_results": ["limit", "count"]
    ]

    /// The call with the names the tool knows, and which of those it needs are missing.
    static func fitted(_ call: AIToolCall, to tool: AIToolDefinition) -> (call: AIToolCall, missing: [String]) {
        var call = call
        for name in tool.parameters.keys.sorted() where call.parameters[name] == nil {
            guard let other = others[name]?.first(where: { call.parameters[$0] != nil && tool.parameters[$0] == nil }) else { continue }
            call.parameters[name] = call.parameters.removeValue(forKey: other)
        }
        let missing = tool.required.filter { name in
            switch call.parameters[name] {
            case nil, .null: true
            case .string(let text): text.isEmpty && name != "tag"
            default: false
            }
        }
        return (call, missing)
    }
}
