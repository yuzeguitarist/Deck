// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension ChatGPTProvider {
    func buildResponsesInput(from messages: [AIMessage]) -> (instructions: String, inputItems: [[String: Any]]) {
        var instructionParts: [String] = []
        var inputItems: [[String: Any]] = []

        for (index, message) in messages.enumerated() {
            switch message.role {
            case .system:
                let text = message.content.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    instructionParts.append(text)
                }

            case .user:
                let text = responseText(for: message)
                var parts = message.seenPictures.map { ["type": "input_image", "image_url": $0.dataURL] }
                if !text.isEmpty { parts.insert(["type": "input_text", "text": text], at: 0) }
                if parts.isEmpty { continue }
                inputItems.append([
                    "type": "message",
                    "role": "user",
                    "content": parts
                ])

            case .assistant:
                let toolCalls = message.content.toolCalls ?? []
                let explicitToolOutputIDs = followingToolOutputIDs(
                    in: messages,
                    startIndex: index + 1
                )
                for call in toolCalls {
                    inputItems.append(responsesFunctionCallInputItem(for: call))

                    let callID = call.id.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !callID.isEmpty,
                          !explicitToolOutputIDs.contains(callID),
                          let output = functionCallOutputString(from: call),
                          !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        continue
                    }
                    inputItems.append(
                        responsesFunctionCallOutputInputItem(callID: callID, output: output)
                    )
                }

                let text = responseText(for: message)
                if !text.isEmpty {
                    inputItems.append([
                        "type": "message",
                        "role": "assistant",
                        "content": [
                            ["type": "output_text", "text": text]
                        ]
                    ])
                }

            case .tool:
                let callID = message.content.toolCallId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let output = message.content.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !callID.isEmpty, !output.isEmpty else { continue }
                inputItems.append(
                    responsesFunctionCallOutputInputItem(callID: callID, output: output)
                )
            }
        }

        return (instructions: instructionParts.joined(separator: "\n\n"), inputItems: inputItems)
    }

    private func responseText(for message: AIMessage) -> String {
        message.serializedTextForProvider().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func followingToolOutputIDs(in messages: [AIMessage], startIndex: Int) -> Set<String> {
        guard startIndex < messages.count else { return [] }
        var ids = Set<String>()
        var cursor = startIndex

        while cursor < messages.count, messages[cursor].role == .tool {
            let callID = messages[cursor].content.toolCallId?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !callID.isEmpty {
                ids.insert(callID)
            }
            cursor += 1
        }

        return ids
    }

    func responsesToolPayload(from tool: AIToolDefinition) -> [String: Any] {
        var properties: [String: Any] = [:]
        for (key, value) in tool.parameters {
            var property: [String: Any] = [
                "type": value.type,
                "description": value.description
            ]
            if let enumValues = value.enumValues, !enumValues.isEmpty {
                property["enum"] = enumValues
            }
            if let defaultValue = value.defaultValue {
                property["default"] = defaultValue.foundationObject
            }
            if let items = value.items {
                property["items"] = items.schemaObject()
            }
            properties[key] = property
        }

        return [
            "type": "function",
            "name": tool.name,
            "description": tool.description,
            "strict": false,
            "parameters": [
                "type": "object",
                "properties": properties,
                "required": tool.required,
                "additionalProperties": false
            ]
        ]
    }

    func responsesFunctionCallInputItem(for toolCall: AIToolCall) -> [String: Any] {
        [
            "type": "function_call",
            "call_id": toolCall.id,
            "name": toolCall.tool,
            "arguments": toolCallArgumentsString(toolCall.parameters)
        ]
    }

    func responsesFunctionCallOutputInputItem(callID: String, output: String) -> [String: Any] {
        [
            "type": "function_call_output",
            "call_id": callID,
            "output": output
        ]
    }

    private func toolCallArgumentsString(_ parameters: [String: AIJSONValue]) -> String {
        let object = parameters.mapValues { $0.foundationObject }
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: []),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    func functionCallOutputString(from toolCall: AIToolCall) -> String? {
        guard let result = toolCall.result else { return nil }

        switch result {
        case .string(let text):
            return text
        case .number(let value):
            return String(value)
        case .bool(let value):
            return value ? "true" : "false"
        case .null:
            return "null"
        case .object, .array:
            let value = result.foundationObject
            guard JSONSerialization.isValidJSONObject(value),
                  let data = try? JSONSerialization.data(withJSONObject: value, options: []),
                  let text = String(data: data, encoding: .utf8) else {
                return nil
            }
            return text
        }
    }

    func functionCallOutputString(from execution: AIToolExecutionResult) -> String {
        guard let result = execution.toolCall.result else {
            return execution.outputText
        }

        switch result {
        case .string(let text):
            return text
        case .number(let value):
            return String(value)
        case .bool(let value):
            return value ? "true" : "false"
        case .null:
            return "null"
        case .object, .array:
            let value = result.foundationObject
            guard JSONSerialization.isValidJSONObject(value),
                  let data = try? JSONSerialization.data(withJSONObject: value, options: []),
                  let text = String(data: data, encoding: .utf8) else {
                return execution.outputText
            }
            return text
        }
    }

    func parseModelAndReasoning(from rawModel: String) -> (model: String, reasoningEffort: String?) {
        let normalized = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return (AIProviderType.chatgpt.defaultModel, nil)
        }

        let lower = normalized.lowercased()
        let mapping: [(suffix: String, effort: String)] = [
            ("-max", "max"),
            ("-x-high", "xhigh"),
            ("-xhigh", "xhigh"),
            ("-extra-high", "xhigh"),
            ("-extrahigh", "xhigh"),
            ("-high", "high"),
            ("-medium", "medium"),
            ("-low", "low"),
            ("-minimal", "minimal"),
            ("-none", "none")
        ]

        for item in mapping {
            if lower.hasSuffix(item.suffix) {
                let cut = normalized.index(normalized.endIndex, offsetBy: -item.suffix.count)
                let base = String(normalized[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !base.isEmpty {
                    return (base, item.effort)
                }
            }
        }

        return (normalized, nil)
    }
}
