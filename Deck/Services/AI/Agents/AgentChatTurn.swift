// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// A turn of a Deck chat taken apart for a command-line agent: Deck's standing instructions, the
// context of this turn, the conversation before it, the new message, and what the turn's text is
// for a session that has the conversation and for one that does not.

import Foundation

/// One turn of a chat, taken apart for an agent session: Deck's standing instructions, the context
/// of this turn, the conversation before it, and the new message.
nonisolated struct AgentChatTurn: Sendable {
    let instructions: String
    let turnContext: String?
    let history: [AgentHistoryEntry]
    /// Fingerprints of the user messages before the new one.
    let earlier: [String]
    let message: String
    let messageFingerprint: String
    private let tool: AgentCLITool

    init(messages: [AIMessage], context: AIProviderCallContext?, tool: AgentCLITool, hasTools: Bool) {
        self.tool = tool
        let systemText = messages.filter { $0.role == .system }.map(\.content.text).joined(separator: "\n\n")
        let conversation = messages.filter { $0.role != .system }
        let lastUser = conversation.lastIndex { $0.role == .user }
        var history: [AgentHistoryEntry] = []
        var earlier: [String] = []
        for (index, message) in conversation.enumerated() where index != lastUser {
            switch message.role {
            case .user:
                let text = message.serializedTextForProvider()
                earlier.append(AgentSessionLedger.fingerprint(text))
                history.append(AgentHistoryEntry(role: .user, text: text))
            case .assistant:
                let text = AIHiddenTagFilter.strip(message.content.text)
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    history.append(AgentHistoryEntry(role: .assistant, text: text))
                }
            case .system, .tool:
                break
            }
        }
        let message = lastUser.map { conversation[$0].serializedTextForProvider() } ?? ""
        self.history = history
        self.earlier = earlier
        self.message = message
        messageFingerprint = AgentSessionLedger.fingerprint(message)

        instructions = Self.instructions(standing: context?.standingInstructions ?? systemText, tool: tool, hasTools: hasTools)
        turnContext = context?.standingInstructions == nil ? nil : context?.turnContext
    }

    /// Deck's standing instructions, with how the agent names Deck's tools when it has them.
    static func instructions(standing: String, tool: AgentCLITool, hasTools: Bool) -> String {
        hasTools ? standing + "\n\n" + toolNote(for: tool) : standing
    }

    /// The turn's text: a new session also gets the conversation so far, and Deck's instructions
    /// when its agent takes no system prompt.
    func text(isNew: Bool, context: String?) -> String {
        AgentTurnText(
            instructions: isNew && tool == .cursor ? instructions : nil,
            history: isNew ? history : [],
            context: context,
            message: message,
            limit: tool.messageLimit
        ).text
    }

    /// How each agent names Deck's tools; models that call a tool by its bare name are told it does not exist.
    private static func toolNote(for tool: AgentCLITool) -> String {
        let server = AgentToolBridge.serverName
        switch tool {
        case .claudeCode:
            return "Deck's tools are the tools of the MCP server named \(server). Call them by their full names, mcp__\(server)__ followed by the tool name, for example mcp__\(server)__search_clipboard."
        case .antigravity:
            return "Deck's tools are the tools of the MCP server named \(server). Call them by their full names, mcp_\(server)_ followed by the tool name, for example mcp_\(server)_search_clipboard."
        case .cursor:
            return "Deck's tools are the tools of the MCP server named \(server)."
        }
    }
}
