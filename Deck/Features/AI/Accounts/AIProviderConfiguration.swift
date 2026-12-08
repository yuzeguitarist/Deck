// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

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
    var anthropicEffort: String = ""

    var openRouterModel: String = ""

    var compatibleBaseURL: String = ""
    var compatibleModel: String = ""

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
        configuration.anthropicEffort = DeckUserDefaults.aiAnthropicEffort
        configuration.openRouterModel = DeckUserDefaults.aiOpenRouterModel
        configuration.compatibleBaseURL = DeckUserDefaults.aiCompatibleBaseURL
        configuration.compatibleModel = DeckUserDefaults.aiCompatibleModel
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
        DeckUserDefaults.aiAnthropicEffort = anthropicEffort

        DeckUserDefaults.aiOpenRouterModel = openRouterModel

        DeckUserDefaults.aiCompatibleBaseURL = compatibleBaseURL
        DeckUserDefaults.aiCompatibleModel = compatibleModel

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
        case .compatible: return compatibleModel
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
        case .compatible: compatibleModel = model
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
        case .anthropic: return anthropicEffort
        case .cursor, .openaiAPI, .openRouter, .compatible, .ollama: return ""
        }
    }

    mutating func setEffort(_ effort: String, for provider: AIProviderType) {
        switch provider {
        case .claude: claudeEffort = effort
        case .chatgpt: chatGPTEffort = effort
        case .gemini: geminiEffort = effort
        case .anthropic: anthropicEffort = effort
        case .cursor, .openaiAPI, .openRouter, .compatible, .ollama: break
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
        case .compatible:
            return compatibleBaseURL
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
