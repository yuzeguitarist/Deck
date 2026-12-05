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

nonisolated enum AIAttachmentType: String, Codable, Sendable, Equatable {
    case text
    case url
    case code
    case color
    case imageOCR = "image_ocr"
}

nonisolated enum AIJSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case object([String: AIJSONValue])
    case array([AIJSONValue])
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([String: AIJSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([AIJSONValue].self) {
            self = .array(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var intValue: Int? {
        switch self {
        case .number(let value):
            guard value.isFinite else { return nil }
            return Int(exactly: value)
        case .string(let value):
            return Int(value)
        default:
            return nil
        }
    }

    var objectValue: [String: AIJSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var foundationObject: Any {
        switch self {
        case .string(let value):
            return value
        case .number(let value):
            return value
        case .bool(let value):
            return value
        case .object(let value):
            return value.mapValues { $0.foundationObject }
        case .array(let value):
            return value.map { $0.foundationObject }
        case .null:
            return NSNull()
        }
    }

    static func from(any value: Any) -> AIJSONValue {
        if value is NSNull {
            return .null
        }
        if let value = value as? String {
            return .string(value)
        }
        if let value = value as? Bool {
            return .bool(value)
        }
        if let value = value as? NSNumber {
            if CFGetTypeID(value) == CFBooleanGetTypeID() {
                return .bool(value.boolValue)
            }
            return .number(value.doubleValue)
        }
        if let value = value as? [String: Any] {
            return .object(value.mapValues { AIJSONValue.from(any: $0) })
        }
        if let value = value as? [Any] {
            return .array(value.map { AIJSONValue.from(any: $0) })
        }
        return .string(String(describing: value))
    }
}

nonisolated struct AIMessageAttachment: Codable, Sendable, Equatable {
    static let maxFullContentCharacters = 120_000

    var type: AIAttachmentType
    var displayText: String
    var fullContent: String
    var ocrText: String?
    var sourceItemId: String?

    init(
        type: AIAttachmentType,
        displayText: String,
        fullContent: String,
        ocrText: String?,
        sourceItemId: String?
    ) {
        self.type = type
        self.displayText = displayText
        self.fullContent = Self.limitedFullContent(fullContent)
        self.ocrText = ocrText.map(Self.limitedFullContent)
        self.sourceItemId = sourceItemId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(AIAttachmentType.self, forKey: .type)
        let displayText = try container.decode(String.self, forKey: .displayText)
        let fullContent = try container.decode(String.self, forKey: .fullContent)
        let ocrText = try container.decodeIfPresent(String.self, forKey: .ocrText)
        let sourceItemId = try container.decodeIfPresent(String.self, forKey: .sourceItemId)
        self.init(
            type: type,
            displayText: displayText,
            fullContent: fullContent,
            ocrText: ocrText,
            sourceItemId: sourceItemId
        )
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case displayText
        case fullContent
        case ocrText
        case sourceItemId
    }

    private static func limitedFullContent(_ text: String) -> String {
        guard text.count > maxFullContentCharacters else {
            return text
        }

        return String(text.prefix(maxFullContentCharacters))
            + "\n\n[Deck truncated this AI attachment from \(text.count) to \(maxFullContentCharacters) characters to keep memory usage stable.]"
    }

    @MainActor
    static func fromClipboardItem(_ item: ClipboardItem) -> AIMessageAttachment? {
        switch item.itemType {
        case .text:
            return AIMessageAttachment(
                type: .text,
                displayText: item.searchText.aiAttachmentPreview(maxCharacters: 9),
                fullContent: item.searchText,
                ocrText: nil,
                sourceItemId: item.id.map(String.init) ?? item.uniqueId
            )
        case .url:
            return AIMessageAttachment(
                type: .url,
                displayText: item.searchText.aiAttachmentPreview(maxCharacters: 9),
                fullContent: item.searchText,
                ocrText: nil,
                sourceItemId: item.id.map(String.init) ?? item.uniqueId
            )
        case .code:
            return AIMessageAttachment(
                type: .code,
                displayText: item.searchText.aiAttachmentPreview(maxCharacters: 9),
                fullContent: item.searchText,
                ocrText: nil,
                sourceItemId: item.id.map(String.init) ?? item.uniqueId
            )
        case .color:
            let content = item.searchText
            return AIMessageAttachment(
                type: .color,
                displayText: content.aiAttachmentPreview(maxCharacters: 9),
                fullContent: content,
                ocrText: nil,
                sourceItemId: item.id.map(String.init) ?? item.uniqueId
            )
        case .image:
            guard let ocr = item.ocrTextForImage, !ocr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return AIMessageAttachment(
                type: .imageOCR,
                displayText: ocr.aiAttachmentPreview(maxCharacters: 9),
                fullContent: ocr,
                ocrText: ocr,
                sourceItemId: item.id.map(String.init) ?? item.uniqueId
            )
        case .richText, .file:
            return nil
        }
    }
}

nonisolated struct AIToolParameter: Codable, Sendable {
    var type: String
    var description: String
    var enumValues: [String]?
    var defaultValue: AIJSONValue?
    var items: AIToolArrayItems?

    init(
        type: String,
        description: String,
        enumValues: [String]? = nil,
        defaultValue: AIJSONValue? = nil,
        items: AIToolArrayItems? = nil
    ) {
        self.type = type
        self.description = description
        self.enumValues = enumValues
        self.defaultValue = defaultValue
        self.items = items
    }

    enum CodingKeys: String, CodingKey {
        case type
        case description
        case enumValues = "enum"
        case defaultValue = "default"
        case items
    }
}

nonisolated struct AIToolArrayItems: Codable, Sendable {
    var type: String
    var enumValues: [String]?

    init(type: String, enumValues: [String]? = nil) {
        self.type = type
        self.enumValues = enumValues
    }

    enum CodingKeys: String, CodingKey {
        case type
        case enumValues = "enum"
    }

    func schemaObject() -> [String: Any] {
        var object: [String: Any] = ["type": type]
        if let enumValues, !enumValues.isEmpty {
            object["enum"] = enumValues
        }
        return object
    }
}

nonisolated struct AIToolDefinition: Codable, Sendable {
    var name: String
    var description: String
    var parameters: [String: AIToolParameter]
    var required: [String]
    var needsApproval: Bool

    init(
        name: String,
        description: String,
        parameters: [String: AIToolParameter],
        required: [String] = [],
        needsApproval: Bool = false
    ) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.required = required
        self.needsApproval = needsApproval
    }

    func openAIToolPayload() -> [String: Any] {
        var properties: [String: Any] = [:]
        for (key, value) in parameters {
            var prop: [String: Any] = [
                "type": value.type,
                "description": value.description
            ]
            if let enumValues = value.enumValues, !enumValues.isEmpty {
                prop["enum"] = enumValues
            }
            if let defaultValue = value.defaultValue {
                prop["default"] = defaultValue.foundationObject
            }
            if let items = value.items {
                prop["items"] = items.schemaObject()
            }
            properties[key] = prop
        }

        return [
            "type": "function",
            "function": [
                "name": name,
                "description": description,
                "parameters": [
                    "type": "object",
                    "properties": properties,
                    "required": required
                ]
            ]
        ]
    }

    func anthropicToolPayload() -> [String: Any] {
        var properties: [String: Any] = [:]
        for (key, value) in parameters {
            var prop: [String: Any] = [
                "type": value.type,
                "description": value.description
            ]
            if let enumValues = value.enumValues, !enumValues.isEmpty {
                prop["enum"] = enumValues
            }
            if let defaultValue = value.defaultValue {
                prop["default"] = defaultValue.foundationObject
            }
            if let items = value.items {
                prop["items"] = items.schemaObject()
            }
            properties[key] = prop
        }

        return [
            "name": name,
            "description": description,
            "input_schema": [
                "type": "object",
                "properties": properties,
                "required": required
            ]
        ]
    }
}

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

nonisolated struct AIMessageContent: Codable, Sendable, Equatable {
    var text: String
    var attachments: [AIMessageAttachment]
    var format: AIContentFormat?
    var toolCalls: [AIToolCall]?
    var toolCallId: String?
    /// DeepSeek / thinking-mode models require this echoed back on subsequent turns (`messages[].reasoning_content`).
    var reasoningContent: String?

    var attachment: AIMessageAttachment? {
        get { attachments.first }
        set { attachments = newValue.map { [$0] } ?? [] }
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
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        format = try container.decodeIfPresent(AIContentFormat.self, forKey: .format)
        toolCalls = try container.decodeIfPresent([AIToolCall].self, forKey: .toolCalls)
        toolCallId = try container.decodeIfPresent(String.self, forKey: .toolCallId)
        reasoningContent = try container.decodeIfPresent(String.self, forKey: .reasoningContent)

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

    func openAIMessagePayload() -> [String: Any] {
        switch role {
        case .system, .user:
            let text = serializedTextForProvider()
            return [
                "role": role.rawValue,
                "content": text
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
            return [
                "role": role.rawValue,
                "content": text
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

    /// What a user message says to a model, its attachments written into the text.
    func serializedTextForProvider() -> String {
        guard role == .user, !content.attachments.isEmpty else {
            return content.text
        }

        let originalText = content.text
        if content.attachments.count == 1, let attachment = content.attachments.first {
            let trimmedText = originalText.trimmingCharacters(in: .whitespacesAndNewlines)
            let attachmentText = attachment.fullContent
            let trimmedAttachment = attachmentText.trimmingCharacters(in: .whitespacesAndNewlines)

            guard !trimmedAttachment.isEmpty else {
                return originalText
            }

            if attachment.type == .imageOCR {
                if !trimmedText.isEmpty, trimmedText != trimmedAttachment {
                    return originalText + "\n\nThe following text was extracted from an image via OCR:\n" + attachmentText
                }
                return "The following text was extracted from an image via OCR:\n" + attachmentText
            }

            if trimmedText.isEmpty || trimmedText == trimmedAttachment {
                return attachmentText
            }

            return originalText + "\n\nHere is the clipboard content you attached:\n" + attachmentText
        }

        let whitespace = CharacterSet.whitespacesAndNewlines
        var serialized = originalText.trimmingCharacters(in: whitespace).isEmpty ? "" : originalText
        for (index, attachment) in content.attachments.enumerated() {
            guard !attachment.fullContent.trimmingCharacters(in: whitespace).isEmpty else { continue }
            if !serialized.isEmpty {
                serialized.append("\n\n")
            }
            let number = index + 1
            serialized.append(attachment.type == .imageOCR ? "Image OCR #\(number):\n" : "Attachment #\(number):\n")
            serialized.append(contentsOf: attachment.fullContent)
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
        let object = call.parameters.mapValues(\.foundationObject)
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: []),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}

private extension String {
    func aiAttachmentPreview(maxCharacters: Int) -> String {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let short = String(trimmed.prefix(maxCharacters))
        return trimmed.count > maxCharacters ? short + "..." : short
    }
}
