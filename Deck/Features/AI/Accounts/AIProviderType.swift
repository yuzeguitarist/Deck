// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum AIProviderType: String, CaseIterable, Codable, Identifiable, Sendable {
    /// The Claude plan, through Claude Code.
    case claude
    /// The ChatGPT plan, signed in to in Deck.
    case chatgpt
    /// The Cursor plan, through the Cursor CLI.
    case cursor
    /// The Google AI plan, through the Antigravity CLI.
    case gemini
    case anthropic
    case openaiAPI = "openai_api"
    case openRouter = "openrouter"
    /// Any other service with OpenAI's API, so that it does not take the place of an OpenAI account.
    case compatible = "openai_compatible"
    case ollama

    var id: String { rawValue }

    /// Runs on the user's plan through that plan's own command-line tool.
    nonisolated var isCommandLine: Bool {
        self == .claude || self == .cursor || self == .gemini
    }

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .chatgpt: return "ChatGPT"
        case .cursor: return "Cursor"
        case .gemini: return "Gemini"
        case .anthropic: return NSLocalizedString("Anthropic API", comment: "AI provider: Anthropic API")
        case .openaiAPI: return NSLocalizedString("OpenAI API", comment: "AI provider: OpenAI API")
        case .openRouter: return "OpenRouter"
        case .compatible: return NSLocalizedString("OpenAI 兼容 API", comment: "AI provider: any other service with OpenAI's API")
        case .ollama: return NSLocalizedString("本地 AI", comment: "AI provider: local AI")
        }
    }

    /// The model used when none was chosen: the first of the provider's own list when Deck has read it.
    nonisolated var defaultModel: String {
        if let first = AIModelCatalogCache.models(for: self).first {
            return first.id
        }
        return fallbackModel
    }

    /// Used only until the provider's list has been read once.
    nonisolated var fallbackModel: String {
        switch self {
        case .claude: return "sonnet"
        case .chatgpt, .openaiAPI: return "gpt-6.2-sol"
        case .cursor: return "auto"
        case .gemini: return "gemini-4-neon"
        case .anthropic: return "claude-sonnet-5-5"
        case .openRouter, .compatible, .ollama: return ""
        }
    }
}

enum LocalAIClient: String, CaseIterable, Codable, Identifiable, Sendable {
    case ollama
    case lmStudio
    case openAICompatible

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ollama: return "Ollama"
        case .lmStudio: return "LM Studio"
        case .openAICompatible: return NSLocalizedString("其他 OpenAI 兼容服务", comment: "Local AI client")
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .ollama: return "http://localhost:11434"
        case .lmStudio: return "http://localhost:1234/v1"
        case .openAICompatible: return "http://localhost:8080/v1"
        }
    }
}
