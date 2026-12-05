// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Output of the command-line tools that run a subscription (Claude Code, Cursor CLI,
// Antigravity CLI), read as text deltas, a final answer or an error, and the tool calls
// a model writes into its answer for Deck to run.

import Foundation

nonisolated enum AgentCLIFlavor: Sendable {
    case claudeCode
    case cursor
    case antigravity
}

nonisolated enum AgentCLIEvent: Equatable, Sendable {
    case textDelta(String)
    /// The run ended; `text` is the whole answer when the tool reports it.
    case finished(text: String?)
    case failed(String)
}

/// Reads newline-delimited JSON as it arrives.
nonisolated struct AgentCLIStreamParser: Sendable {
    let flavor: AgentCLIFlavor
    private var buffer = Data()
    /// Text already reported, for tools that repeat the whole answer so far.
    private var streamedText = ""
    private var sawDelta = false

    init(flavor: AgentCLIFlavor) {
        self.flavor = flavor
    }

    mutating func feed(_ data: Data) -> [AgentCLIEvent] {
        buffer.append(data)
        var events: [AgentCLIEvent] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            events += parse(line: Data(line))
        }
        return events
    }

    mutating func finish() -> [AgentCLIEvent] {
        guard !buffer.isEmpty else { return [] }
        let rest = buffer
        buffer.removeAll()
        return parse(line: rest)
    }

    private mutating func parse(line: Data) -> [AgentCLIEvent] {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return [] }
        switch flavor {
        case .claudeCode:
            return claude(object)
        case .cursor:
            return cursor(object)
        case .antigravity:
            return antigravity(object)
        }
    }

    private mutating func claude(_ object: [String: Any]) -> [AgentCLIEvent] {
        switch object["type"] as? String {
        case "stream_event":
            guard let event = object["event"] as? [String: Any],
                  event["type"] as? String == "content_block_delta",
                  let delta = event["delta"] as? [String: Any],
                  delta["type"] as? String == "text_delta",
                  let text = delta["text"] as? String, !text.isEmpty else { return [] }
            sawDelta = true
            streamedText += text
            return [.textDelta(text)]
        case "assistant":
            // Without partial messages the whole message arrives at once.
            guard !sawDelta, let message = object["message"] as? [String: Any] else { return [] }
            return appendWhole(Self.text(ofContent: message["content"]))
        case "result":
            let text = object["result"] as? String
            if object["is_error"] as? Bool == true || (object["subtype"] as? String ?? "success") != "success" {
                return [.failed(Self.firstNonEmpty(text, Self.errorsText(object["errors"]), object["subtype"] as? String) ?? "")]
            }
            return [.finished(text: text)]
        default:
            return []
        }
    }

    private mutating func cursor(_ object: [String: Any]) -> [AgentCLIEvent] {
        switch object["type"] as? String {
        case "assistant":
            guard let message = object["message"] as? [String: Any] else { return [] }
            return appendWhole(Self.text(ofContent: message["content"]))
        case "result":
            let text = object["result"] as? String
            if object["is_error"] as? Bool == true || (object["subtype"] as? String ?? "success") != "success" {
                return [.failed(Self.firstNonEmpty(text, object["subtype"] as? String) ?? "")]
            }
            return [.finished(text: text)]
        case "error":
            return [.failed(Self.firstNonEmpty(object["message"] as? String, object["error"] as? String) ?? "")]
        default:
            return []
        }
    }

    private mutating func antigravity(_ object: [String: Any]) -> [AgentCLIEvent] {
        switch object["event"] as? String {
        case "step_update":
            guard let update = object["step_update"] as? [String: Any],
                  update["step_type"] as? String == "agent_response",
                  let text = update["text_delta"] as? String, !text.isEmpty else { return [] }
            streamedText += text
            return [.textDelta(text)]
        case "result":
            let result = object["result"] as? [String: Any] ?? [:]
            let status = (result["status"] as? String ?? "").uppercased()
            let text = result["response"] as? String
            if status != "SUCCESS" {
                return [.failed(Self.firstNonEmpty(result["error"] as? String, text, status) ?? "")]
            }
            return [.finished(text: text)]
        case "error":
            let error = object["error"] as? [String: Any]
            return [.failed(Self.firstNonEmpty(error?["message"] as? String, object["message"] as? String) ?? "")]
        default:
            return []
        }
    }

    /// Reports only what is new when a tool repeats the answer so far, and all of it otherwise.
    private mutating func appendWhole(_ text: String) -> [AgentCLIEvent] {
        guard !text.isEmpty else { return [] }
        if text.hasPrefix(streamedText) {
            let new = String(text.dropFirst(streamedText.count))
            streamedText = text
            return new.isEmpty ? [] : [.textDelta(new)]
        }
        streamedText += text
        return [.textDelta(text)]
    }

    private static func text(ofContent content: Any?) -> String {
        if let text = content as? String { return text }
        guard let blocks = content as? [[String: Any]] else { return "" }
        return blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
    }

    private static func errorsText(_ errors: Any?) -> String? {
        if let list = errors as? [String] { return list.joined(separator: "\n") }
        if let list = errors as? [[String: Any]] {
            return list.compactMap { $0["message"] as? String }.joined(separator: "\n")
        }
        return nil
    }

    private static func firstNonEmpty(_ candidates: String?...) -> String? {
        candidates.lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }
}

// MARK: - Tool calls written into the answer

/// Command-line tools run the model with their own tools turned off. Deck describes its tools in
/// the prompt; the model asks for one by writing a tagged JSON object, Deck runs it and starts the
/// next turn with the result.
nonisolated enum AgentToolRelay {
    static let openTag = "<deck_tool_call>"
    static let closeTag = "</deck_tool_call>"

    struct Call: Equatable, Sendable {
        var name: String
        /// The arguments object as JSON text.
        var arguments: String
    }

    struct Tool: Sendable {
        var name: String
        var description: String
        /// JSON Schema of the arguments, as JSON text.
        var parameters: String
    }

    /// What the model is told about Deck's tools and how to call one.
    static func instructions(for tools: [Tool]) -> String {
        guard !tools.isEmpty else { return "" }
        let list = tools.map { tool in
            "- \(tool.name): \(tool.description)\n  arguments: \(tool.parameters)"
        }.joined(separator: "\n")
        return """
        <deck_tools>
        You can use these tools of the Deck app. To use one, end your reply with one or more blocks of exactly this form and nothing after them:
        \(openTag){"name": "tool_name", "arguments": {...}}\(closeTag)
        The arguments must be a JSON object matching the schema. Deck runs the tools and sends the results in the next message; then continue. Never invent results. If no tool is needed, answer normally.

        \(list)
        </deck_tools>
        """
    }

    /// Splits an answer into the text people see and the tool calls in it.
    static func extract(from text: String) -> (visible: String, calls: [Call]) {
        var visible = ""
        var calls: [Call] = []
        var rest = Substring(text)
        while let open = rest.range(of: openTag) {
            visible += rest[..<open.lowerBound]
            let afterOpen = rest[open.upperBound...]
            guard let close = afterOpen.range(of: closeTag) else {
                rest = ""
                break
            }
            if let call = parse(String(afterOpen[..<close.lowerBound])) {
                calls.append(call)
            }
            rest = afterOpen[close.upperBound...]
        }
        visible += rest
        return (visible.trimmingCharacters(in: .whitespacesAndNewlines), calls)
    }

    private static func parse(_ body: String) -> Call? {
        guard let data = body.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = object["name"] as? String, !name.isEmpty else { return nil }
        let arguments = object["arguments"] ?? [String: Any]()
        guard JSONSerialization.isValidJSONObject(arguments),
              let argumentData = try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]),
              let argumentText = String(data: argumentData, encoding: .utf8) else {
            return Call(name: name, arguments: "{}")
        }
        return Call(name: name, arguments: argumentText)
    }
}

/// Hides tool-call blocks from text while it streams, so they are never shown even for a moment.
nonisolated struct AgentToolCallTextFilter: Sendable {
    private var pending = ""
    private var insideCall = false

    mutating func consume(_ text: String) -> String {
        pending += text
        return drain(final: false)
    }

    mutating func finish() -> String {
        drain(final: true)
    }

    private mutating func drain(final: Bool) -> String {
        var visible = ""
        while !pending.isEmpty {
            if insideCall {
                guard let close = pending.range(of: AgentToolRelay.closeTag) else {
                    if final { pending = "" }
                    break
                }
                pending.removeSubrange(pending.startIndex..<close.upperBound)
                insideCall = false
                continue
            }
            if let open = pending.range(of: AgentToolRelay.openTag) {
                visible += pending[..<open.lowerBound]
                pending.removeSubrange(pending.startIndex..<open.upperBound)
                insideCall = true
                continue
            }
            if final {
                visible += pending
                pending = ""
                break
            }
            // Hold back a tail that could be the start of the open tag.
            let keep = Self.partialTagLength(at: pending)
            visible += pending.dropLast(keep)
            pending = String(pending.suffix(keep))
            break
        }
        return visible
    }

    private static func partialTagLength(at text: String) -> Int {
        let tag = AgentToolRelay.openTag
        for length in stride(from: min(tag.count - 1, text.count), through: 1, by: -1)
        where tag.hasPrefix(text.suffix(length)) {
            return length
        }
        return 0
    }
}
