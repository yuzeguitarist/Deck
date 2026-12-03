// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum AIProviderType: String, CaseIterable, Codable, Identifiable, Sendable {
    case chatgpt
    case openaiAPI = "openai_api"
    case anthropic
    case ollama

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .chatgpt: return NSLocalizedString("ChatGPT 订阅", comment: "AI provider: ChatGPT subscription")
        case .openaiAPI: return NSLocalizedString("OpenAI API", comment: "AI provider: OpenAI API")
        case .anthropic: return NSLocalizedString("Anthropic API", comment: "AI provider: Anthropic API")
        case .ollama: return NSLocalizedString("本地 AI", comment: "AI provider: local AI")
        }
    }

    var defaultModel: String {
        switch self {
        case .chatgpt:
            return "gpt-6.1-terra"
        case .openaiAPI:
            return "gpt-6.1-terra"
        case .anthropic:
            return "claude-sonnet-5-5"
        case .ollama:
            return ""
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

struct AIProviderConfiguration: Codable, Sendable {
    var providerType: AIProviderType

    var chatGPTModel: String

    var openAIBaseURL: String
    var openAIModel: String

    var anthropicBaseURL: String
    var anthropicModel: String

    var ollamaBaseURL: String
    var ollamaModel: String
    var localAIClient: LocalAIClient = .ollama

    init(
        providerType: AIProviderType = .openaiAPI,
        chatGPTModel: String = AIProviderType.chatgpt.defaultModel,
        openAIBaseURL: String = "https://api.openai.com/v1",
        openAIModel: String = AIProviderType.openaiAPI.defaultModel,
        anthropicBaseURL: String = "https://api.anthropic.com/v1",
        anthropicModel: String = AIProviderType.anthropic.defaultModel,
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
        return AIProviderConfiguration(
            providerType: AIProviderType(rawValue: DeckUserDefaults.aiProviderType) ?? .openaiAPI,
            chatGPTModel: migratedModel(DeckUserDefaults.aiChatGPTModel, oldDefault: "", provider: .chatgpt),
            openAIBaseURL: DeckUserDefaults.aiOpenAIBaseURL,
            openAIModel: migratedModel(DeckUserDefaults.aiOpenAIModel, oldDefault: "", provider: .openaiAPI),
            anthropicBaseURL: DeckUserDefaults.aiAnthropicBaseURL,
            anthropicModel: migratedModel(DeckUserDefaults.aiAnthropicModel, oldDefault: "", provider: .anthropic),
            ollamaBaseURL: DeckUserDefaults.aiOllamaBaseURL,
            ollamaModel: DeckUserDefaults.aiOllamaModel,
            localAIClient: LocalAIClient(rawValue: DeckUserDefaults.aiLocalAIClient) ?? .ollama
        )
    }

    private static func migrateModelDefaultsIfNeeded() {
        guard DeckUserDefaults.aiModelCatalogVersion < 1 else { return }
        // Remove the retired built-in Zen profile without sending its credentials to OpenAI.
        if let legacyURL = URL(string: DeckUserDefaults.aiOpenAIBaseURL),
           legacyURL.host?.lowercased() == "opencode.ai",
           legacyURL.path == "/zen" || legacyURL.path.hasPrefix("/zen/") {
            AIKeychainService.shared.deleteAPIKey(for: .openaiAPI)
            DeckUserDefaults.aiOpenAIBaseURL = "https://api.openai.com/v1"
            DeckUserDefaults.aiOpenAIModel = AIProviderType.openaiAPI.defaultModel
        }
        DeckUserDefaults.aiChatGPTModel = migratedModel(DeckUserDefaults.aiChatGPTModel, oldDefault: "gpt-5.3-codex-medium", provider: .chatgpt)
        DeckUserDefaults.aiOpenAIModel = migratedModel(DeckUserDefaults.aiOpenAIModel, oldDefault: "gpt-5.3", provider: .openaiAPI, migrate: isOfficialOpenAIBaseURL(DeckUserDefaults.aiOpenAIBaseURL))
        DeckUserDefaults.aiAnthropicModel = migratedModel(DeckUserDefaults.aiAnthropicModel, oldDefault: "claude-sonnet-4-6", provider: .anthropic, migrate: URL(string: DeckUserDefaults.aiAnthropicBaseURL)?.host == "api.anthropic.com")
        DeckUserDefaults.aiModelCatalogVersion = 1
    }

    static func isOfficialOpenAIBaseURL(_ baseURL: String) -> Bool {
        URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() == "api.openai.com"
    }

    private static func migratedModel(_ value: String, oldDefault: String, provider: AIProviderType, migrate: Bool = true) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || (migrate && trimmed == oldDefault) ? provider.defaultModel : trimmed
    }

    func persistToUserDefaults() {
        DeckUserDefaults.aiProviderType = providerType.rawValue
        DeckUserDefaults.aiChatGPTModel = chatGPTModel

        DeckUserDefaults.aiOpenAIBaseURL = openAIBaseURL
        DeckUserDefaults.aiOpenAIModel = openAIModel

        DeckUserDefaults.aiAnthropicBaseURL = anthropicBaseURL
        DeckUserDefaults.aiAnthropicModel = anthropicModel

        DeckUserDefaults.aiOllamaBaseURL = ollamaBaseURL
        DeckUserDefaults.aiOllamaModel = ollamaModel
        DeckUserDefaults.aiLocalAIClient = localAIClient.rawValue
    }

    var selectedModel: String {
        switch providerType {
        case .chatgpt:
            return chatGPTModel
        case .openaiAPI:
            return openAIModel.isEmpty ? providerType.defaultModel : openAIModel
        case .anthropic:
            return anthropicModel.isEmpty ? providerType.defaultModel : anthropicModel
        case .ollama:
            return ollamaModel.isEmpty ? providerType.defaultModel : ollamaModel
        }
    }

    var selectedBaseURL: String {
        switch providerType {
        case .chatgpt:
            return "https://api.openai.com/v1"
        case .openaiAPI:
            return openAIBaseURL
        case .anthropic:
            return anthropicBaseURL
        case .ollama:
            return ollamaBaseURL
        }
    }
}
