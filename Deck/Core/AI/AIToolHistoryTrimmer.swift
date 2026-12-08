// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// Makes room in the history of an answer that calls many tools, by taking out what the earliest of
/// them returned. The model can call them again.
nonisolated enum AIToolHistoryTrimmer {
    static let note = "[Removed to make room. Call the tool again if this is still needed.]"
    /// The newest results are what the model is working with.
    private static let kept = 3

    /// Shortens a request's messages, in the form of any of the services, until they take at most
    /// `limit` tokens or only the newest results are left. Says whether it changed anything.
    @discardableResult
    static func trim(_ messages: inout [[String: Any]], toFit limit: Int) -> Bool {
        var size = messages.reduce(0) { $0 + tokens(in: $1) }
        guard size > limit else { return false }
        var isChanged = false
        let results = messages.indices.filter { outputs(of: messages[$0]).contains { $0 != note } }
        for index in results.dropLast(kept) where size > limit {
            let before = tokens(in: messages[index])
            removeOutputs(from: &messages[index])
            size -= before - tokens(in: messages[index])
            isChanged = true
        }
        return isChanged
    }

    /// About what a picture takes. Its letters in a request say nothing about that.
    private static let picture = 2_500

    private static func tokens(in value: Any) -> Int {
        switch value {
        case let text as String: return AITokenEstimator.estimateTokenCount(for: text)
        case let fields as [String: Any]:
            if let type = fields["type"] as? String, ["image", "image_url", "input_image"].contains(type) { return picture }
            return fields.reduce(4) { $0 + ($1.key == "images" ? picture * (($1.value as? [Any])?.count ?? 0) : tokens(in: $1.value)) }
        case let list as [Any]: return list.reduce(0) { $0 + tokens(in: $1) }
        default: return 1
        }
    }

    /// The texts tools returned in a message: OpenAI's and Ollama's tool messages, the Responses
    /// API's function outputs, or Anthropic's tool results inside a user message.
    private static func outputs(of message: [String: Any]) -> [String] {
        if message["role"] as? String == "tool" { return [message["content"] as? String].compactMap { $0 } }
        if message["type"] as? String == "function_call_output" { return [message["output"] as? String].compactMap { $0 } }
        guard let blocks = message["content"] as? [[String: Any]] else { return [] }
        return blocks.filter { $0["type"] as? String == "tool_result" }.compactMap { $0["content"] as? String }
    }

    private static func removeOutputs(from message: inout [String: Any]) {
        if message["role"] as? String == "tool" {
            message["content"] = note
        } else if message["type"] as? String == "function_call_output" {
            message["output"] = note
        } else if var blocks = message["content"] as? [[String: Any]] {
            for index in blocks.indices where blocks[index]["type"] as? String == "tool_result" {
                blocks[index]["content"] = note
            }
            message["content"] = blocks
        }
    }
}
