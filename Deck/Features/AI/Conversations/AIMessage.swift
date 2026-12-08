// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated enum AIMessageRole: String, Codable, Sendable, Equatable {
    case system
    case user
    case assistant
    case tool
}

nonisolated enum AIContentFormat: String, Codable, Sendable, Equatable {
    case markdown
    case plain
}

nonisolated struct AIMessageContent: Codable, Sendable, Equatable {
    var text: String
    var attachments: [AIMessageAttachment]
    var format: AIContentFormat?
    var toolCalls: [AIToolCall]?
    var toolCallId: String?
    /// DeepSeek / thinking-mode models require this echoed back on subsequent turns (`messages[].reasoning_content`).
    var reasoningContent: String?
    /// The answer was stopped, or failed, before it was complete.
    var interrupted: Bool?
    /// What Deck told the model with a message of the person: the time, and facts that were new then. It
    /// stays with the message, so that a service finds the chat as it was and reads only what is new.
    var context: String?

    var attachment: AIMessageAttachment? {
        get { attachments.first }
        set { attachments = newValue.map { [$0] } ?? [] }
    }

    /// Leaves only the pictures the model gets, once everything else that is attached stands in the text.
    mutating func writeOutAttachments() {
        attachments.removeAll { !$0.isSeen }
    }

    init(
        text: String,
        attachment: AIMessageAttachment? = nil,
        attachments: [AIMessageAttachment] = [],
        format: AIContentFormat? = nil,
        toolCalls: [AIToolCall]? = nil,
        toolCallId: String? = nil,
        reasoningContent: String? = nil
    ) {
        self.text = text
        if !attachments.isEmpty {
            self.attachments = attachments
        } else if let attachment {
            self.attachments = [attachment]
        } else {
            self.attachments = []
        }
        self.format = format
        self.toolCalls = toolCalls
        self.toolCallId = toolCallId
        self.reasoningContent = reasoningContent
    }

    enum CodingKeys: String, CodingKey {
        case text
        case attachment
        case attachments
        case format
        case toolCalls
        case toolCallId
        case reasoningContent
        case interrupted
        case context
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        format = try container.decodeIfPresent(AIContentFormat.self, forKey: .format)
        toolCalls = try container.decodeIfPresent([AIToolCall].self, forKey: .toolCalls)
        toolCallId = try container.decodeIfPresent(String.self, forKey: .toolCallId)
        reasoningContent = try container.decodeIfPresent(String.self, forKey: .reasoningContent)
        interrupted = try container.decodeIfPresent(Bool.self, forKey: .interrupted)
        context = try container.decodeIfPresent(String.self, forKey: .context)

        let decodedAttachments = try container.decodeIfPresent([AIMessageAttachment].self, forKey: .attachments) ?? []
        if !decodedAttachments.isEmpty {
            attachments = decodedAttachments
        } else if let attachment = try container.decodeIfPresent(AIMessageAttachment.self, forKey: .attachment) {
            attachments = [attachment]
        } else {
            attachments = []
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        try container.encodeIfPresent(format, forKey: .format)
        try container.encodeIfPresent(toolCalls, forKey: .toolCalls)
        try container.encodeIfPresent(toolCallId, forKey: .toolCallId)
        try container.encodeIfPresent(reasoningContent, forKey: .reasoningContent)
        try container.encodeIfPresent(interrupted, forKey: .interrupted)
        try container.encodeIfPresent(context, forKey: .context)

        if attachments.count == 1 {
            try container.encode(attachments[0], forKey: .attachment)
        }
        if !attachments.isEmpty {
            try container.encode(attachments, forKey: .attachments)
        }
    }
}

nonisolated struct AIMessage: Codable, Sendable, Identifiable, Equatable {
    var id: UUID
    var role: AIMessageRole
    var timestamp: Date
    var content: AIMessageContent

    init(
        id: UUID = UUID(),
        role: AIMessageRole,
        timestamp: Date = Date(),
        content: AIMessageContent
    ) {
        self.id = id
        self.role = role
        self.timestamp = timestamp
        self.content = content
    }

    static func system(_ text: String) -> AIMessage {
        AIMessage(role: .system, content: AIMessageContent(text: text))
    }

    static func user(text: String, attachment: AIMessageAttachment? = nil) -> AIMessage {
        AIMessage(role: .user, content: AIMessageContent(text: text, attachment: attachment))
    }

    static func user(text: String, attachments: [AIMessageAttachment]) -> AIMessage {
        AIMessage(role: .user, content: AIMessageContent(text: text, attachments: attachments))
    }

    static func assistant(
        text: String,
        format: AIContentFormat = .markdown,
        toolCalls: [AIToolCall]? = nil,
        reasoningContent: String? = nil
    ) -> AIMessage {
        AIMessage(
            role: .assistant,
            content: AIMessageContent(text: text, format: format, toolCalls: toolCalls, reasoningContent: reasoningContent)
        )
    }

    static func tool(toolCallId: String, text: String) -> AIMessage {
        AIMessage(role: .tool, content: AIMessageContent(text: text, format: .plain, toolCallId: toolCallId))
    }

    func providerSerializedText() -> String {
        serializedTextForProvider()
    }

    var isInternalToolDispatchMessage: Bool {
        guard role == .assistant else { return false }
        guard let toolCalls = content.toolCalls, !toolCalls.isEmpty else { return false }
        return content.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isVisibleToUser: Bool {
        switch role {
        case .system, .tool:
            return false
        case .user:
            return true
        case .assistant:
            return !isInternalToolDispatchMessage
        }
    }

    /// The messages as they go into a request: what the model said right before it called tools belongs to
    /// the call, as it did when the model wrote it.
    static func joined(_ messages: [AIMessage]) -> [AIMessage] {
        var joined: [AIMessage] = []
        for message in messages {
            if message.isInternalToolDispatchMessage, let last = joined.last, last.role == .assistant, last.content.toolCalls?.isEmpty != false {
                joined[joined.count - 1].content.toolCalls = message.content.toolCalls
            } else {
                joined.append(message)
            }
        }
        return joined
    }

    /// For Anthropic's API, where the results of a round are one message.
    static func anthropicPayloads(_ messages: [AIMessage]) -> [[String: Any]] {
        func blocks(_ message: [String: Any]) -> [[String: Any]] {
            message["content"] as? [[String: Any]] ?? [["type": "text", "text": message["content"] as? String ?? ""]]
        }
        var payloads: [[String: Any]] = []
        for payload in joined(messages).compactMap({ $0.anthropicMessagePayload() }) {
            if let last = payloads.last, last["role"] as? String == "user", payload["role"] as? String == "user" {
                payloads[payloads.count - 1]["content"] = blocks(last) + blocks(payload)
            } else {
                payloads.append(payload)
            }
        }
        return payloads
    }

    func openAIMessagePayload() -> [String: Any] {
        switch role {
        case .system, .user:
            let text = serializedTextForProvider()
            let pictures = seenPictures.map { ["type": "image_url", "image_url": ["url": $0.dataURL]] as [String: Any] }
            let parts = text.isEmpty ? pictures : [["type": "text", "text": text]] + pictures
            return [
                "role": role.rawValue,
                "content": pictures.isEmpty ? text as Any : parts
            ]
        case .assistant:
            let text = serializedTextForProvider()
            var payload: [String: Any] = [
                "role": role.rawValue,
                "content": text
            ]
            if let reasoning = content.reasoningContent?.trimmingCharacters(in: .whitespacesAndNewlines),
               !reasoning.isEmpty {
                payload["reasoning_content"] = reasoning
            }
            let toolCalls = openAIToolCallPayloads()
            if !toolCalls.isEmpty {
                payload["tool_calls"] = toolCalls
            }
            return payload
        case .tool:
            return [
                "role": role.rawValue,
                "tool_call_id": content.toolCallId ?? "",
                "content": content.text
            ]
        }
    }

    func anthropicMessagePayload() -> [String: Any]? {
        switch role {
        case .system:
            return nil
        case .tool:
            return [
                "role": "user",
                "content": [
                    [
                        "type": "tool_result",
                        "tool_use_id": content.toolCallId ?? "",
                        "content": content.text
                    ]
                ]
            ]
        case .user:
            let text = serializedTextForProvider()
            let pictures = seenPictures.map(\.anthropicBlock)
            let blocks = text.isEmpty ? pictures : pictures + [["type": "text", "text": text]]
            return [
                "role": role.rawValue,
                "content": pictures.isEmpty ? text as Any : blocks
            ]
        case .assistant:
            let text = serializedTextForProvider()
            let toolUses = anthropicToolUseBlocks()
            guard !toolUses.isEmpty else {
                return [
                    "role": role.rawValue,
                    "content": text
                ]
            }

            var contentBlocks: [[String: Any]] = []
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                contentBlocks.append([
                    "type": "text",
                    "text": text
                ])
            }
            contentBlocks.append(contentsOf: toolUses)
            return [
                "role": role.rawValue,
                "content": contentBlocks
            ]
        }
    }

    /// The pictures the model gets beside the text.
    var seenPictures: [AIPicture] {
        content.attachments.filter(\.isSeen).compactMap(\.picture)
    }

    /// What a user message says to a model, with everything attached to it that is text.
    func serializedTextForProvider() -> String {
        guard role == .user, !content.attachments.isEmpty else {
            return content.text
        }

        let originalText = content.text
        if content.attachments.count == 1, let attachment = content.attachments.first {
            let trimmedText = originalText.trimmingCharacters(in: .whitespacesAndNewlines)
            let attachmentText = attachment.textForModel
            let trimmedAttachment = attachmentText.trimmingCharacters(in: .whitespacesAndNewlines)

            guard !trimmedAttachment.isEmpty else {
                return originalText
            }

            if attachment.type == .picture {
                if !trimmedText.isEmpty, trimmedText != trimmedAttachment {
                    return originalText + "\n\n" + attachmentText
                }
                return attachmentText
            }

            if trimmedText.isEmpty || trimmedText == trimmedAttachment {
                return attachmentText
            }

            return originalText + "\n\nAttached:\n" + attachmentText
        }

        let whitespace = CharacterSet.whitespacesAndNewlines
        var serialized = originalText.trimmingCharacters(in: whitespace).isEmpty ? "" : originalText
        for (index, attachment) in content.attachments.enumerated() {
            guard !attachment.textForModel.trimmingCharacters(in: whitespace).isEmpty else { continue }
            if !serialized.isEmpty {
                serialized.append("\n\n")
            }
            serialized.append("Attachment #\(index + 1):\n")
            serialized.append(contentsOf: attachment.textForModel)
        }
        return serialized.isEmpty ? originalText : serialized
    }

    private func openAIToolCallPayloads() -> [[String: Any]] {
        let toolCalls = content.toolCalls ?? []
        return toolCalls.map { call in
            [
                "id": call.id,
                "type": "function",
                "function": [
                    "name": call.tool,
                    "arguments": toolCallArgumentsString(call)
                ]
            ]
        }
    }

    private func anthropicToolUseBlocks() -> [[String: Any]] {
        let toolCalls = content.toolCalls ?? []
        return toolCalls.map { call in
            [
                "type": "tool_use",
                "id": call.id,
                "name": call.tool,
                "input": call.parameters.mapValues(\.foundationObject)
            ]
        }
    }

    private func toolCallArgumentsString(_ call: AIToolCall) -> String {
        // Services reject truncated arguments, so incomplete JSON is replaced.
        if let arguments = call.arguments, (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) is [String: Any] { return arguments }
        return AIJSONValue.object(call.parameters).compactJSON
    }
}

nonisolated extension AIMessageAttachment {
    /// What stands for it in the text of a message; nothing for a picture the model gets itself.
    fileprivate var textForModel: String {
        guard type == .picture else { return fullContent }
        if isSeen { return "" }
        guard !fullContent.isEmpty else { return "[A picture, \(displayText), which cannot be shown to you. There is no text in it.]" }
        return "The following text was extracted from an image via OCR:\n" + fullContent
    }
}

nonisolated extension AIPicture {
    /// As Anthropic's API and Claude Code take it.
    var anthropicBlock: [String: Any] {
        ["type": "image", "source": ["type": "base64", "media_type": type, "data": base64]]
    }
}

extension String {
    func aiAttachmentPreview(maxCharacters: Int) -> String {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let short = String(trimmed.prefix(maxCharacters))
        return trimmed.count > maxCharacters ? short + "..." : short
    }
}
