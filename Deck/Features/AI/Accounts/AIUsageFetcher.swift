// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Reads how much of a plan is used from the provider, without running a model.
enum AIUsageFetcher {
    static func reads(_ provider: AIProviderType) -> Bool {
        provider == .claude || provider == .chatgpt || provider == .gemini
    }

    static func read(_ provider: AIProviderType) async -> AIPlanUsage? {
        switch provider {
        case .claude:
            guard let executable = await AgentCLI.locate(.claudeCode) else { return nil }
            let request = #"{"type":"control_request","request_id":"deck-usage","request":{"subtype":"get_usage","skip_behaviors":true}}"#
            let arguments = [
                "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--safe-mode",
                "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#, "--tools", "", "--no-session-persistence"
            ]
            guard let line = await AgentCLI.converse(
                executable,
                arguments,
                input: Data((request + "\n").utf8),
                timeout: 20,
                isAnswer: { AIPlanUsageReader.isControlResponse($0) }
            ) else { return nil }
            return AIPlanUsageReader.claude(line, readAt: Date())
        case .chatgpt:
            return try? await ChatGPTProvider.subscriptionUsage()
        case .gemini:
            guard let executable = await AgentCLI.locate(.antigravity),
                  let output = await AgentCLI.run(executable, ["-p", "/usage", "--output-format", "json"], timeout: 45) else { return nil }
            return AIPlanUsageReader.antigravity(output.text, readAt: Date())
        case .cursor, .anthropic, .openaiAPI, .openRouter, .compatible, .ollama:
            return nil
        }
    }
}
