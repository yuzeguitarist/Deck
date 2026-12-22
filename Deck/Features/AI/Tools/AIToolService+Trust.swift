// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Decides which URLs the model may open without approval, to prevent data exfiltration through prompt injection.

import Foundation

extension AIToolService {
    /// Tools whose results count as private content.
    private nonisolated static let revealing: Set<String> = [
        "search_clipboard", "read_clipboard", "transform_text", "list_templates",
        "read_session_context", "run_script_transform", "look_in_folder",
        "list_smart_rules", "read_smart_rule", "read_script_plugin",
        "clipboard_stats", "list_tags"
    ]

    /// A result can introduce private data, never permission to open a URL.
    func note(_ result: AIToolExecutionResult) {
        guard let context = currentExecutionContext, context.mode == .chat, let chat = context.conversationID,
              Self.revealsPrivateData(result.toolCall) else { return }
        _ = stateLock.withLock { privateChats.insert(chat) }
    }

    private nonisolated static func revealsPrivateData(_ call: AIToolCall) -> Bool {
        revealing.contains(call.tool) || call.steps?.contains { revealing.contains($0.tool) } == true
    }

    /// Snapshot of the current execution context's web trust state, synchronized across concurrent tool calls.
    /// Smart Rule executions always treat the triggering clip as private content and trust only URLs/terms
    /// explicitly written in the user's own Smart Rule prompt (fail-closed against clipboard prompt injection).
    func currentWebTrust() async -> AIWebTrust? {
        guard let context = currentExecutionContext else { return nil }
        switch context.mode {
        case .chat:
            let history = context.history
            var trust = await Task.detached { Self.trust(in: history) }.value
            if let chat = context.conversationID, stateLock.withLock({ privateChats.contains(chat) }) {
                trust.sawPrivate()
            }
            return trust
        case .smartRule:
            var trust = AIWebTrust()
            trust.sawPrivate()
            if let prompt = context.smartRulePrompt {
                trust.trustAuthorPrompt(prompt)
            }
            return trust
        }
    }

    /// Whether opening `address` needs approval.
    func asks(beforeOpening address: String) async -> Bool {
        guard let trust = await currentWebTrust() else { return currentExecutionContext != nil }
        return trust.asks(before: address)
    }

    /// Whether sending `query` to an external web search needs approval.
    func asks(beforeSearching query: String) async -> Bool {
        guard let trust = await currentWebTrust() else { return currentExecutionContext != nil }
        return trust.asks(beforeSearching: query)
    }

    /// Rebuilds the state from the saved messages of a chat.
    private nonisolated static func trust(in history: [AIMessage]) -> AIWebTrust {
        var trust = AIWebTrust()
        for message in history {
            switch message.role {
            case .user:
                trust.readMessage(message.content.text)
                if !message.content.attachments.isEmpty { trust.sawPrivate() }
            case .assistant:
                if message.content.toolCalls?.contains(where: revealsPrivateData) == true { trust.sawPrivate() }
            case .tool, .system:
                break
            }
        }
        return trust
    }
}
