// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

struct AIToolScopedSource: Sendable {
    let itemID: Int64
    let uniqueID: String
    let type: String
    let appName: String
    let content: String
    let timestamp: Int64
}

struct AIToolExecutionContext: Sendable {
    enum Mode: Sendable {
        case chat
        case smartRule
    }

    let mode: Mode
    let autoApprove: Bool
    let scopedSource: AIToolScopedSource?
    let conversationID: UUID?
    let memoryTurnID: UUID?
    let approvalHandler: (@Sendable (AIToolCall) async -> Bool)?

    static let chat = chatContext()

    static func chatContext(
        conversationID: UUID? = nil,
        memoryTurnID: UUID? = nil,
        approvalHandler: (@Sendable (AIToolCall) async -> Bool)? = nil
    ) -> AIToolExecutionContext {
        AIToolExecutionContext(
            mode: .chat,
            autoApprove: false,
            scopedSource: nil,
            conversationID: conversationID,
            memoryTurnID: memoryTurnID,
            approvalHandler: approvalHandler
        )
    }

    static func smartRule(source: AIToolScopedSource) -> AIToolExecutionContext {
        AIToolExecutionContext(
            mode: .smartRule,
            autoApprove: true,
            scopedSource: source,
            conversationID: nil,
            memoryTurnID: nil,
            approvalHandler: nil
        )
    }
}

enum AIToolExecutionContextScope {
    @TaskLocal static var current: AIToolExecutionContext?
}
