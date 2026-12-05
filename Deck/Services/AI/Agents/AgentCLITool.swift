// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// The command-line tools that carry the user's AI plans, and what Deck knows about each: its
// names, how it is installed and signed in, and how much of one message it reads.

import Foundation

nonisolated enum AgentCLITool: String, CaseIterable, Sendable {
    case claudeCode
    case cursor
    case antigravity

    init?(provider: AIProviderType) {
        switch provider {
        case .claude: self = .claudeCode
        case .cursor: self = .cursor
        case .gemini: self = .antigravity
        default: return nil
        }
    }

    var provider: AIProviderType {
        switch self {
        case .claudeCode: return .claude
        case .cursor: return .cursor
        case .antigravity: return .gemini
        }
    }

    /// The name people know the tool by.
    var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .cursor: return "Cursor CLI"
        case .antigravity: return "Antigravity CLI"
        }
    }

    var executableNames: [String] {
        switch self {
        case .claudeCode: return ["claude"]
        case .cursor: return ["cursor-agent", "agent"]
        case .antigravity: return ["agy"]
        }
    }

    /// The most of one message the agent reads, in UTF-8 bytes. The Antigravity CLI cuts a message
    /// at about 190 KB; the Cursor CLI is held to the same.
    var messageLimit: Int {
        switch self {
        case .claudeCode: return 400_000
        case .cursor, .antigravity: return 160_000
        }
    }

    /// The vendor's documented install command.
    var installCommand: String {
        switch self {
        case .claudeCode: return "curl -fsSL https://claude.ai/install.sh | bash"
        case .cursor: return "curl -fsSL https://cursor.com/install | bash"
        case .antigravity: return "curl -fsSL https://antigravity.google/cli/install.sh | bash"
        }
    }

    /// The command that signs in, run in Terminal so the tool can open its own browser page.
    var signInArguments: [String] {
        switch self {
        case .claudeCode: return ["auth", "login", "--claudeai"]
        case .cursor: return ["login"]
        case .antigravity: return []
        }
    }
}
