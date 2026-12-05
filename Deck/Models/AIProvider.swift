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
        case .openRouter, .ollama: return ""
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

/// A model of a provider, and the effort to run it at (empty: the model's own default).
struct AIModelChoice: Codable, Equatable, Sendable {
    var provider: AIProviderType
    var model: String
    var effort: String = ""
}

/// Runs a piece of work on another model than the chat's (smart rules have their own).
nonisolated enum AIModelOverride {
    @TaskLocal static var current: AIModelChoice?
}

/// The models Deck has read from each provider, kept between launches.
nonisolated enum AIModelCatalogCache {
    private static let key = "aiModelCatalogs"

    private struct Entry: Codable {
        var models: [AIModelInfo]
        var updatedAt: Date
    }

    static func models(for provider: AIProviderType) -> [AIModelInfo] {
        entries()[provider.rawValue]?.models ?? []
    }

    static func updatedAt(for provider: AIProviderType) -> Date? {
        entries()[provider.rawValue]?.updatedAt
    }

    static func store(_ models: [AIModelInfo], for provider: AIProviderType) {
        var all = entries()
        all[provider.rawValue] = Entry(models: models, updatedAt: Date())
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func remove(_ provider: AIProviderType) {
        var all = entries()
        all[provider.rawValue] = nil
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private static func entries() -> [String: Entry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return decoded
    }
}

struct AIProviderConfiguration: Codable, Sendable {
    var providerType: AIProviderType

    var chatGPTModel: String
    var chatGPTEffort: String = ""

    var claudeModel: String = ""
    var claudeEffort: String = ""
    var cursorModel: String = ""
    var geminiModel: String = ""
    var geminiEffort: String = ""

    var openAIBaseURL: String
    var openAIModel: String

    var anthropicBaseURL: String
    var anthropicModel: String

    var openRouterModel: String = ""

    var ollamaBaseURL: String
    var ollamaModel: String
    var localAIClient: LocalAIClient = .ollama

    static let openRouterBaseURL = "https://openrouter.ai/api/v1"

    init(
        providerType: AIProviderType = .openaiAPI,
        chatGPTModel: String = "",
        openAIBaseURL: String = "https://api.openai.com/v1",
        openAIModel: String = "",
        anthropicBaseURL: String = "https://api.anthropic.com/v1",
        anthropicModel: String = "",
        ollamaBaseURL: String = "http://localhost:11434",
        ollamaModel: String = "",
        localAIClient: LocalAIClient = .ollama
    ) {
        self.providerType = providerType
        self.chatGPTModel = chatGPTModel
        self.openAIBaseURL = openAIBaseURL
        self.openAIModel = openAIModel
        self.anthropicBaseURL = anthropicBaseURL
        self.anthropicModel = anthropicModel
        self.ollamaBaseURL = ollamaBaseURL
        self.ollamaModel = ollamaModel
        self.localAIClient = localAIClient
    }

    static func fromUserDefaults() -> AIProviderConfiguration {
        migrateModelDefaultsIfNeeded()
        var configuration = AIProviderConfiguration(
            providerType: AIProviderType(rawValue: DeckUserDefaults.aiProviderType) ?? .openaiAPI,
            chatGPTModel: DeckUserDefaults.aiChatGPTModel,
            openAIBaseURL: DeckUserDefaults.aiOpenAIBaseURL,
            openAIModel: DeckUserDefaults.aiOpenAIModel,
            anthropicBaseURL: DeckUserDefaults.aiAnthropicBaseURL,
            anthropicModel: DeckUserDefaults.aiAnthropicModel,
            ollamaBaseURL: DeckUserDefaults.aiOllamaBaseURL,
            ollamaModel: DeckUserDefaults.aiOllamaModel,
            localAIClient: LocalAIClient(rawValue: DeckUserDefaults.aiLocalAIClient) ?? .ollama
        )
        configuration.chatGPTEffort = DeckUserDefaults.aiChatGPTEffort
        configuration.claudeModel = DeckUserDefaults.aiClaudeModel
        configuration.claudeEffort = DeckUserDefaults.aiClaudeEffort
        configuration.cursorModel = DeckUserDefaults.aiCursorModel
        configuration.geminiModel = DeckUserDefaults.aiGeminiModel
        configuration.geminiEffort = DeckUserDefaults.aiGeminiEffort
        configuration.openRouterModel = DeckUserDefaults.aiOpenRouterModel
        return configuration
    }

    /// Built-in defaults that were stored once become "follow the provider's newest model",
    /// so a model nobody picked does not stay behind when the provider moves on.
    private static func migrateModelDefaultsIfNeeded() {
        let version = DeckUserDefaults.aiModelCatalogVersion
        guard version < 2 else { return }
        if version < 1 {
            // Remove the retired built-in Zen profile without sending its credentials to OpenAI.
            if let legacyURL = URL(string: DeckUserDefaults.aiOpenAIBaseURL),
               legacyURL.host?.lowercased() == "opencode.ai",
               legacyURL.path == "/zen" || legacyURL.path.hasPrefix("/zen/") {
                AIKeychainService.shared.deleteAPIKey(for: .openaiAPI)
                DeckUserDefaults.aiOpenAIBaseURL = "https://api.openai.com/v1"
                DeckUserDefaults.aiOpenAIModel = ""
            }
        }
        let retiredChatGPT: Set<String> = ["gpt-5.3-codex-medium", "gpt-6.1-terra"]
        if retiredChatGPT.contains(DeckUserDefaults.aiChatGPTModel) {
            DeckUserDefaults.aiChatGPTModel = ""
        }
        if isOfficialOpenAIBaseURL(DeckUserDefaults.aiOpenAIBaseURL),
           ["gpt-5.3", "gpt-6.1-terra"].contains(DeckUserDefaults.aiOpenAIModel) {
            DeckUserDefaults.aiOpenAIModel = ""
        }
        if URL(string: DeckUserDefaults.aiAnthropicBaseURL)?.host == "api.anthropic.com",
           ["claude-sonnet-4-6", "claude-sonnet-5-5"].contains(DeckUserDefaults.aiAnthropicModel) {
            DeckUserDefaults.aiAnthropicModel = ""
        }
        DeckUserDefaults.aiModelCatalogVersion = 2
    }

    static func isOfficialOpenAIBaseURL(_ baseURL: String) -> Bool {
        URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() == "api.openai.com"
    }

    func persistToUserDefaults() {
        DeckUserDefaults.aiProviderType = providerType.rawValue
        DeckUserDefaults.aiChatGPTModel = chatGPTModel
        DeckUserDefaults.aiChatGPTEffort = chatGPTEffort
        DeckUserDefaults.aiClaudeModel = claudeModel
        DeckUserDefaults.aiClaudeEffort = claudeEffort
        DeckUserDefaults.aiCursorModel = cursorModel
        DeckUserDefaults.aiGeminiModel = geminiModel
        DeckUserDefaults.aiGeminiEffort = geminiEffort

        DeckUserDefaults.aiOpenAIBaseURL = openAIBaseURL
        DeckUserDefaults.aiOpenAIModel = openAIModel

        DeckUserDefaults.aiAnthropicBaseURL = anthropicBaseURL
        DeckUserDefaults.aiAnthropicModel = anthropicModel

        DeckUserDefaults.aiOpenRouterModel = openRouterModel

        DeckUserDefaults.aiOllamaBaseURL = ollamaBaseURL
        DeckUserDefaults.aiOllamaModel = ollamaModel
        DeckUserDefaults.aiLocalAIClient = localAIClient.rawValue
    }

    /// The model stored for a provider, empty when the provider's default is used.
    func storedModel(for provider: AIProviderType) -> String {
        switch provider {
        case .claude: return claudeModel
        case .chatgpt: return chatGPTModel
        case .cursor: return cursorModel
        case .gemini: return geminiModel
        case .anthropic: return anthropicModel
        case .openaiAPI: return openAIModel
        case .openRouter: return openRouterModel
        case .ollama: return ollamaModel
        }
    }

    mutating func setModel(_ model: String, for provider: AIProviderType) {
        switch provider {
        case .claude: claudeModel = model
        case .chatgpt: chatGPTModel = model
        case .cursor: cursorModel = model
        case .gemini: geminiModel = model
        case .anthropic: anthropicModel = model
        case .openaiAPI: openAIModel = model
        case .openRouter: openRouterModel = model
        case .ollama: ollamaModel = model
        }
    }

    func effort(for provider: AIProviderType) -> String {
        if let override = AIModelOverride.current, override.provider == provider {
            return override.effort
        }
        switch provider {
        case .claude: return claudeEffort
        case .chatgpt: return chatGPTEffort
        case .gemini: return geminiEffort
        default: return ""
        }
    }

    mutating func setEffort(_ effort: String, for provider: AIProviderType) {
        switch provider {
        case .claude: claudeEffort = effort
        case .chatgpt: chatGPTEffort = effort
        case .gemini: geminiEffort = effort
        default: break
        }
    }

    func model(for provider: AIProviderType) -> String {
        if let override = AIModelOverride.current, override.provider == provider, !override.model.isEmpty {
            return override.model
        }
        let stored = storedModel(for: provider).trimmingCharacters(in: .whitespacesAndNewlines)
        return stored.isEmpty ? provider.defaultModel : stored
    }

    var selectedModel: String {
        model(for: providerType)
    }

    var selectedChoice: AIModelChoice {
        AIModelChoice(provider: providerType, model: selectedModel, effort: effort(for: providerType))
    }

    var selectedBaseURL: String {
        switch providerType {
        case .chatgpt:
            return "https://api.openai.com/v1"
        case .openaiAPI:
            return openAIBaseURL
        case .anthropic:
            return anthropicBaseURL
        case .openRouter:
            return Self.openRouterBaseURL
        case .ollama:
            return ollamaBaseURL
        case .claude, .cursor, .gemini:
            return ""
        }
    }

    /// The model smart rules run AI actions on: their own choice, or the chat model.
    static func ruleChoice() -> AIModelChoice {
        let configuration = fromUserDefaults()
        guard let provider = AIProviderType(rawValue: DeckUserDefaults.aiRulesProviderType) else {
            return configuration.selectedChoice
        }
        let model = DeckUserDefaults.aiRulesModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return AIModelChoice(
            provider: provider,
            model: model.isEmpty ? configuration.model(for: provider) : model,
            effort: DeckUserDefaults.aiRulesEffort
        )
    }
}
