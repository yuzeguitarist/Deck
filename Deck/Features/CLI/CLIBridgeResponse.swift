// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated struct CLIBridgeRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data
}

nonisolated struct CLIBridgeResponse: Sendable {
    let statusCode: Int
    let reason: String
    let headers: [String: String]
    let body: Data

    static func ok(_ body: String, contentType: String = "text/plain; charset=utf-8") -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 200,
            reason: "OK",
            headers: ["Content-Type": contentType],
            body: Data(body.utf8)
        )
    }

    static func okData(_ body: Data, contentType: String = "application/json; charset=utf-8") -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 200,
            reason: "OK",
            headers: ["Content-Type": contentType],
            body: body
        )
    }

    static func noContent() -> CLIBridgeResponse {
        CLIBridgeResponse(statusCode: 204, reason: "No Content", headers: [:], body: Data())
    }

    static func badRequest(_ message: String) -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 400,
            reason: "Bad Request",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

    static func notFound() -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 404,
            reason: "Not Found",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data("Not Found".utf8)
        )
    }

    static func methodNotAllowed(allowed: String) -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 405,
            reason: "Method Not Allowed",
            headers: [
                "Content-Type": "text/plain; charset=utf-8",
                "Allow": allowed
            ],
            body: Data("Method Not Allowed".utf8)
        )
    }

    static func payloadTooLarge() -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 413,
            reason: "Payload Too Large",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data("Payload Too Large".utf8)
        )
    }

    static func locked(_ message: String) -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 423,
            reason: "Locked",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

    static func forbidden(_ message: String) -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 403,
            reason: "Forbidden",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

    static func internalServerError(_ message: String) -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 500,
            reason: "Internal Server Error",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }
}

struct CLIBridgeAIRunRequest: Decodable {
    let prompt: String
    let text: String?
    let attachment: String?
    let intent: String?
    let provider: String?
    let autoSave: Bool?
    let tagId: Int?
}

struct CLIBridgeAISearchRequest: Decodable {
    let prompt: String
    let query: String
    let mode: String?
    let limit: Int?
}

struct CLIBridgeAITransformRequest: Decodable {
    let prompt: String
    let text: String
    let pluginId: String?
    let templateId: String?
    let autoSave: Bool?
    let tagId: Int?
}

struct CLIBridgePasteQuickRequest: Decodable {
    let index: Int?
    let asPlainText: Bool?
    let pasteboardOnly: Bool?
    let targetBundleId: String?
    /// DB row id of the focused card when queue mode uses "start from focused card".
    let selectedItemId: Int64?
}

struct CLIBridgeAIToolCallSummary: Encodable {
    let id: String
    let tool: String
    let parameters: [String: AIJSONValue]
    let result: AIJSONValue?
    let approved: Bool?
}

struct CLIBridgeAIResponsePayload: Encodable {
    let ok: Bool
    let endpoint: String
    let conversationId: String
    let text: String
    let toolCalls: [CLIBridgeAIToolCallSummary]
    let searchResult: AIJSONValue?
    let pluginId: String?
    let pluginOutput: String?
    let templateId: String?
    let savedItemId: Int64?
    let warning: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case endpoint
        case conversationId = "conversation_id"
        case text
        case toolCalls = "tool_calls"
        case searchResult = "search_result"
        case pluginId = "plugin_id"
        case pluginOutput = "plugin_output"
        case templateId = "template_id"
        case savedItemId = "saved_item_id"
        case warning
    }
}

struct CLIBridgeAIExecutionSummary {
    let conversationId: UUID
    let assistantText: String
    let toolCalls: [AIToolCall]
}
