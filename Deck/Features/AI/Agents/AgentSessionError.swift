// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// The ways a command-line agent's session can fail, in words for the chat.

import Foundation

nonisolated enum AgentSessionError: LocalizedError, Equatable {
    /// The session to continue is gone; a new one has to take the conversation from the start.
    case cannotResume
    case signedOut(AgentCLITool)
    case couldNotStart(AgentCLITool, String)
    case notResponding(AgentCLITool)
    /// The agent's process ended during the turn.
    case exited(AgentCLITool, String)
    /// The agent takes no pictures.
    case cannotSee(AgentCLITool)

    var errorDescription: String? {
        switch self {
        case .cannotResume:
            return NSLocalizedString("无法继续此对话。请开始新对话。", comment: "AI agent: the saved session cannot be continued")
        case .signedOut(let tool):
            return String(
                format: NSLocalizedString("未登录“%@”。请在 AI 设置中登录，然后重试。", comment: "AI agent: the command-line tool is signed out"),
                tool.displayName
            )
        case .couldNotStart(let tool, let detail):
            let message = String(format: NSLocalizedString("无法启动“%@”。", comment: "AI agent: the command-line tool failed to start"), tool.displayName)
            return detail.isEmpty ? message : message + "\n" + detail
        case .notResponding(let tool):
            return String(format: NSLocalizedString("“%@”没有响应。请重试。", comment: "AI agent: the command-line tool stopped answering"), tool.displayName)
        case .exited(let tool, let detail):
            let message = String(format: NSLocalizedString("“%@”意外退出。请重试。", comment: "AI agent: the command-line tool exited during a reply"), tool.displayName)
            return detail.isEmpty ? message : message + "\n" + detail
        case .cannotSee(let tool):
            return String(format: NSLocalizedString("“%@”不支持图片。", comment: "AI agent: the command-line tool takes no pictures"), tool.displayName)
        }
    }

    /// The last lines of an agent's error output, for a message.
    static func detail(_ errorOutput: String) -> String {
        let lines = errorOutput
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.suffix(3).joined(separator: "\n")
    }
}
