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

nonisolated struct AIToolExecutionContext: Sendable {
    enum Mode: Sendable {
        case chat
        case smartRule
    }

    let mode: Mode
    let permissions: AIPermissionMode
    let scopedSource: AIToolScopedSource?
    let smartRulePrompt: String?
    let conversationID: UUID?
    let memoryTurnID: UUID?
    let approvalHandler: AIToolApprovalHandler?
    /// Whether an approval for the chat does not count for what cannot be taken back.
    var asksEveryTime = false
    /// Folders attached to the chat.
    var folders: [URL] = []
    /// The tools that may be used, also in scripts; nil for all.
    var tools: Set<String>?
    /// Told about a call that begins, and about a script that gets on.
    var progress: (@Sendable (AIToolCall) -> Void)?
    /// The chat up to this turn.
    var history: [AIMessage] = []
    /// Whether the caller is a script. Results are not shortened for scripts.
    var isInScript = false

    /// The same context, in which `other` is told about progress, too.
    func reporting(to other: @escaping @Sendable (AIToolCall) -> Void) -> AIToolExecutionContext {
        guard let progress else { return self }
        var context = self
        context.progress = { call in
            progress(call)
            other(call)
        }
        return context
    }

    static let chat = chatContext()

    static func chatContext(
        permissions: AIPermissionMode = .ask,
        conversationID: UUID? = nil,
        memoryTurnID: UUID? = nil,
        approvalHandler: AIToolApprovalHandler? = nil
    ) -> AIToolExecutionContext {
        AIToolExecutionContext(
            mode: .chat,
            permissions: permissions,
            scopedSource: nil,
            smartRulePrompt: nil,
            conversationID: conversationID,
            memoryTurnID: memoryTurnID,
            approvalHandler: approvalHandler
        )
    }

    static func smartRule(source: AIToolScopedSource, prompt: String? = nil) -> AIToolExecutionContext {
        var context = AIToolExecutionContext(
            mode: .smartRule,
            permissions: .full,
            scopedSource: source,
            smartRulePrompt: prompt,
            conversationID: nil,
            memoryTurnID: nil,
            approvalHandler: nil
        )
        context.tools = AIToolService.smartRuleTools
        return context
    }
}

nonisolated enum AIToolExecutionContextScope {
    @TaskLocal static var current: AIToolExecutionContext?
}
