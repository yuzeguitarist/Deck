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

    /// Records the URLs and private content in a result.
    func note(_ result: AIToolExecutionResult) async {
        let call = result.toolCall
        guard let context = currentExecutionContext, context.mode == .chat, let chat = context.conversationID,
              Self.revealing.contains(call.tool) || call.tool == "web_search", let output = call.result else { return }
        let learned = await Task.detached { Self.learned(from: output, of: call.tool, AIWebTrust()) }.value
        stateLock.withLock {
            webTrust[chat, default: AIWebTrust()].formUnion(learned)
        }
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
            if let chat = context.conversationID {
                let recent = stateLock.withLock { webTrust[chat] }
                if let recent { trust.formUnion(recent) }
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
        // Links in web pages are not trusted.
        var pages: Set<String> = []
        for message in history {
            switch message.role {
            case .user:
                trust.readMessage(message.content.text)
                for attachment in message.content.attachments {
                    trust.sawPrivate()
                    trust.learn(from: attachment.fullContent)
                }
            case .assistant:
                for call in message.content.toolCalls ?? [] {
                    let tools = [call.tool] + (call.steps ?? []).map(\.tool)
                    if tools.contains(where: revealing.contains) { trust.sawPrivate() }
                    if call.tool == "web_search", let result = call.result { trust = learned(from: result, of: call.tool, trust) }
                    if !revealing.contains(call.tool) { pages.insert(call.id) }
                }
            case .tool where !pages.contains(message.content.toolCallId ?? ""):
                trust.learn(from: message.content.text)
            case .tool, .system:
                break
            }
        }
        return trust
    }

    private nonisolated static func learned(from output: AIJSONValue, of tool: String, _ trust: AIWebTrust) -> AIWebTrust {
        var trust = trust
        func read(_ value: AIJSONValue) {
            switch value {
            case .string(let text): trust.learn(from: text)
            case .array(let values): values.forEach(read)
            case .object(let fields): fields.values.forEach(read)
            case .number, .bool, .null: break
            }
        }
        if tool == "web_search" {
            // Only the URLs of the results are trusted, not links in their passages.
            if case .array(let results)? = output.objectValue?["results"] {
                results.compactMap { $0.objectValue?["url"]?.stringValue }.forEach { trust.learn(from: $0) }
            }
        } else {
            trust.sawPrivate()
            read(output)
        }
        return trust
    }
}
