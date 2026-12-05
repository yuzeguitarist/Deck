// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Shared orchestration for DeckClip `login` provider setup.

import Foundation

enum DeckClipAIConfigurationError: LocalizedError {
    case unsupportedProvider(String)
    case invalidValue(String)
    case keychainWriteFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedProvider(let provider):
            return String(
                format: NSLocalizedString("不支持的登录提供商：%@", comment: "DeckClip login error: unsupported provider"),
                provider
            )
        case .invalidValue(let message):
            return message
        case .keychainWriteFailed(let provider):
            return String(
                format: NSLocalizedString("无法写入 %@ 的 Keychain 配置。", comment: "DeckClip login error: keychain write failed"),
                provider
            )
        }
    }
}

enum DeckClipAIProviderID: String, CaseIterable {
    case chatgpt
    case openaiAPI = "openai_api"
    case anthropic
    case ollama
    case claude
    case cursor
    case gemini
    case openRouter = "openrouter"

    init(providerType: AIProviderType) {
        switch providerType {
        case .chatgpt: self = .chatgpt
        case .openaiAPI: self = .openaiAPI
        case .anthropic: self = .anthropic
        case .ollama: self = .ollama
        case .claude: self = .claude
        case .cursor: self = .cursor
        case .gemini: self = .gemini
        case .openRouter: self = .openRouter
        }
    }

    var providerType: AIProviderType {
        switch self {
        case .chatgpt: return .chatgpt
        case .openaiAPI: return .openaiAPI
        case .anthropic: return .anthropic
        case .ollama: return .ollama
        case .claude: return .claude
        case .cursor: return .cursor
        case .gemini: return .gemini
        case .openRouter: return .openRouter
        }
    }
}

@MainActor
final class DeckClipAIConfigurationService {
    static let shared = DeckClipAIConfigurationService()

    private init() {}

    private func applyChatGPTConfiguration(tokens: AIOAuthTokens) -> String {
        var configuration = AIProviderConfiguration.fromUserDefaults()
        configuration.providerType = .chatgpt
        configuration.chatGPTModel = normalized(
            configuration.chatGPTModel,
            fallback: AIProviderType.chatgpt.defaultModel
        )
        configuration.persistToUserDefaults()

        return normalizedOptional(tokens.userEmail)
            ?? normalizedOptional(tokens.accountId)
            ?? NSLocalizedString("已登录", comment: "DeckClip login status: signed in")
    }

    func statusPayload() -> [String: Any] {
        let configuration = AIProviderConfiguration.fromUserDefaults()

        return [
            "providers": [
                DeckClipAIProviderID.chatgpt.rawValue: providerPayload(
                    for: .chatgpt,
                    configuration: configuration
                ),
                DeckClipAIProviderID.openaiAPI.rawValue: providerPayload(
                    for: .openaiAPI,
                    configuration: configuration
                ),
                DeckClipAIProviderID.anthropic.rawValue: providerPayload(
                    for: .anthropic,
                    configuration: configuration
                ),
                DeckClipAIProviderID.ollama.rawValue: providerPayload(
                    for: .ollama,
                    configuration: configuration
                ),
                DeckClipAIProviderID.claude.rawValue: providerPayload(
                    for: .claude,
                    configuration: configuration
                ),
                DeckClipAIProviderID.cursor.rawValue: providerPayload(
                    for: .cursor,
                    configuration: configuration
                ),
                DeckClipAIProviderID.gemini.rawValue: providerPayload(
                    for: .gemini,
                    configuration: configuration
                ),
                DeckClipAIProviderID.openRouter.rawValue: providerPayload(
                    for: .openRouter,
                    configuration: configuration
                )
            ]
        ]
    }

    func currentProviderBootstrapPayload() -> [String: Any] {
        let configuration = AIProviderConfiguration.fromUserDefaults()
        let providerID = DeckClipAIProviderID(providerType: configuration.providerType)
        let selectedPayload = providerPayload(for: providerID, configuration: configuration)

        return compactDictionary([
            "provider": providerID.rawValue,
            "configured": selectedPayload["configured"],
            "selected": selectedPayload["selected"],
            "account": selectedPayload["account"],
            "base_url": selectedPayload["base_url"],
            "model": selectedPayload["model"] ?? configuration.selectedModel,
            "providers": statusPayload()["providers"]
        ])
    }

    func isCurrentProviderConfigured() -> Bool {
        (currentProviderBootstrapPayload()["configured"] as? Bool) == true
    }

    func clear(providerID: String) throws -> [String: Any] {
        guard let provider = DeckClipAIProviderID(rawValue: providerID) else {
            throw DeckClipAIConfigurationError.unsupportedProvider(providerID)
        }

        clearConfiguration(for: provider)
        return [
            "status": "ok",
            "provider": provider.rawValue,
            "message": NSLocalizedString("已清空旧配置。", comment: "DeckClip login status: cleared old configuration")
        ]
    }

    func startChatGPTLogin() async throws -> [String: Any] {
        let session = try await AIOAuthService.shared.startBrowserLoginSession(
            openBrowser: true,
            allowManualBrowserFallback: true
        )
        return [
            "status": "pending",
            "provider": DeckClipAIProviderID.chatgpt.rawValue,
            "auth_url": session.authorizeURL.absoluteString,
            "browser_opened": session.browserOpened,
            "message": session.browserOpened
                ? NSLocalizedString("浏览器已打开，如未自动跳转可手动打开下方链接。", comment: "DeckClip login status: browser opened")
                : NSLocalizedString("未能自动打开浏览器，请手动打开下方链接继续登录。", comment: "DeckClip login status: browser open failed")
        ]
    }

    func waitForChatGPTLogin() async throws -> [String: Any] {
        let tokens = try await AIOAuthService.shared.waitForCurrentBrowserLogin()
        let account = applyChatGPTConfiguration(tokens: tokens)

        return [
            "status": "ok",
            "provider": DeckClipAIProviderID.chatgpt.rawValue,
            "account": account,
            "message": String(
                format: NSLocalizedString("当前账号：%@", comment: "DeckClip login status: current account"),
                account
            )
        ]
    }

    func cancelChatGPTLogin() -> [String: Any] {
        AIOAuthService.shared.cancelCurrentLogin()
        return [
            "status": "ok",
            "provider": DeckClipAIProviderID.chatgpt.rawValue,
            "message": NSLocalizedString("已取消 ChatGPT 登录流程。", comment: "DeckClip login status: chatgpt login cancelled")
        ]
    }

    func configureOpenAI(baseURL: String, model: String, apiKey: String) throws -> [String: Any] {
        let normalizedKey = normalized(apiKey, fallback: "")
        guard !normalizedKey.isEmpty else {
            throw DeckClipAIConfigurationError.invalidValue(
                NSLocalizedString("API Key 不能为空", comment: "DeckClip login error: api key required")
            )
        }

        guard AIKeychainService.shared.setAPIKey(normalizedKey, for: .openaiAPI) else {
            throw DeckClipAIConfigurationError.keychainWriteFailed("OpenAI")
        }

        var configuration = AIProviderConfiguration.fromUserDefaults()
        configuration.providerType = .openaiAPI
        configuration.openAIBaseURL = normalized(
            baseURL,
            fallback: "https://api.openai.com/v1"
        )
        configuration.openAIModel = normalized(
            model,
            fallback: AIProviderType.openaiAPI.defaultModel
        )
        configuration.persistToUserDefaults()

        return [
            "status": "ok",
            "provider": DeckClipAIProviderID.openaiAPI.rawValue,
            "message": NSLocalizedString("已切换到 OpenAI API。", comment: "DeckClip login status: switched to OpenAI API")
        ]
    }

    func configureAnthropic(baseURL: String, model: String, apiKey: String) throws -> [String: Any] {
        let normalizedKey = normalized(apiKey, fallback: "")
        guard !normalizedKey.isEmpty else {
            throw DeckClipAIConfigurationError.invalidValue(
                NSLocalizedString("API Key 不能为空", comment: "DeckClip login error: api key required")
            )
        }

        guard AIKeychainService.shared.setAPIKey(normalizedKey, for: .anthropic) else {
            throw DeckClipAIConfigurationError.keychainWriteFailed("Anthropic")
        }

        var configuration = AIProviderConfiguration.fromUserDefaults()
        configuration.providerType = .anthropic
        configuration.anthropicBaseURL = normalized(
            baseURL,
            fallback: "https://api.anthropic.com/v1"
        )
        configuration.anthropicModel = normalized(
            model,
            fallback: AIProviderType.anthropic.defaultModel
        )
        configuration.persistToUserDefaults()

        return [
            "status": "ok",
            "provider": DeckClipAIProviderID.anthropic.rawValue,
            "message": NSLocalizedString("已切换到 Anthropic API。", comment: "DeckClip login status: switched to Anthropic API")
        ]
    }

    func configureOllama(baseURL: String, model: String) throws -> [String: Any] {
        let normalizedBaseURL = normalized(baseURL, fallback: "")
        let normalizedModel = normalized(model, fallback: "")
        guard !normalizedBaseURL.isEmpty else {
            throw DeckClipAIConfigurationError.invalidValue(
                NSLocalizedString("Base URL 不能为空", comment: "DeckClip login error: base url required")
            )
        }
        guard !normalizedModel.isEmpty else {
            throw DeckClipAIConfigurationError.invalidValue(
                NSLocalizedString("Model 不能为空", comment: "DeckClip login error: model required")
            )
        }

        var configuration = AIProviderConfiguration.fromUserDefaults()
        configuration.providerType = .ollama
        configuration.localAIClient = .ollama
        configuration.ollamaBaseURL = normalized(
            baseURL,
            fallback: "http://localhost:11434"
        )
        configuration.ollamaModel = normalized(
            model,
            fallback: AIProviderType.ollama.defaultModel
        )
        configuration.persistToUserDefaults()

        return [
            "status": "ok",
            "provider": DeckClipAIProviderID.ollama.rawValue,
            "message": NSLocalizedString("已切换到 Ollama。", comment: "DeckClip login status: switched to Ollama")
        ]
    }

    private func providerPayload(
        for provider: DeckClipAIProviderID,
        configuration: AIProviderConfiguration
    ) -> [String: Any] {
        let selected = configuration.providerType == provider.providerType

        switch provider {
        case .chatgpt:
            let account = normalizedOptional(AIOAuthService.shared.currentUserEmail())
                ?? normalizedOptional(AIOAuthService.shared.currentAccountId())
            return compactDictionary([
                "configured": AIOAuthService.shared.isLoggedIn(),
                "selected": selected,
                "account": account,
                "model": normalizedOptional(configuration.chatGPTModel)
                    ?? AIProviderType.chatgpt.defaultModel
            ])

        case .openaiAPI:
            return compactDictionary([
                "configured": hasUsableOpenAIAPIKey(),
                "selected": selected,
                "base_url": normalizedOptional(configuration.openAIBaseURL)
                    ?? "https://api.openai.com/v1",
                "model": normalizedOptional(configuration.openAIModel)
                    ?? AIProviderType.openaiAPI.defaultModel
            ])

        case .anthropic:
            return compactDictionary([
                "configured": hasAPIKey(for: .anthropic),
                "selected": selected,
                "base_url": normalizedOptional(configuration.anthropicBaseURL)
                    ?? "https://api.anthropic.com/v1",
                "model": normalizedOptional(configuration.anthropicModel)
                    ?? AIProviderType.anthropic.defaultModel
            ])

        case .ollama:
            return compactDictionary([
                "configured": !configuration.ollamaModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && (try? AIEndpoint.url(baseURL: configuration.ollamaBaseURL, path: "models")) != nil,
                "selected": selected,
                "client": configuration.localAIClient.rawValue,
                "base_url": normalizedOptional(configuration.ollamaBaseURL)
                    ?? "http://localhost:11434",
                "model": normalizedOptional(configuration.ollamaModel)
                    ?? AIProviderType.ollama.defaultModel
            ])

        case .claude, .cursor, .gemini, .openRouter:
            return compactDictionary([
                "configured": AIAccountStore.shared.isUsable(provider.providerType),
                "selected": selected,
                "model": configuration.model(for: provider.providerType)
            ])
        }
    }

    private func clearConfiguration(for provider: DeckClipAIProviderID) {
        let previousConfiguration = AIProviderConfiguration.fromUserDefaults()

        switch provider {
        case .chatgpt:
            AIOAuthService.shared.cancelCurrentLogin()
            AIOAuthService.shared.clearChatGPTDerivedOpenAIAPIKeyIfNeeded()
            AIOAuthService.shared.logout()
            removeStoredDefaults([
                .aiChatGPTModel
            ])

        case .openaiAPI:
            AIKeychainService.shared.deleteAPIKey(for: .openaiAPI)
            removeStoredDefaults([
                .aiOpenAIBaseURL,
                .aiOpenAIModel
            ])

        case .anthropic:
            AIKeychainService.shared.deleteAPIKey(for: .anthropic)
            removeStoredDefaults([
                .aiAnthropicBaseURL,
                .aiAnthropicModel
            ])

        case .ollama:
            AIKeychainService.shared.deleteAPIKey(for: .ollama)
            removeStoredDefaults([
                .aiOllamaBaseURL,
                .aiOllamaModel,
                .aiLocalAIClient
            ])

        case .claude, .cursor, .gemini, .openRouter:
            AIAccountStore.shared.remove(provider.providerType)
        }

        if previousConfiguration.providerType == provider.providerType {
            DeckUserDefaults.aiProviderType = fallbackProvider(excluding: provider).rawValue
        }
    }

    private func fallbackProvider(excluding clearedProvider: DeckClipAIProviderID) -> AIProviderType {
        let currentConfiguration = AIProviderConfiguration.fromUserDefaults()

        if clearedProvider != .chatgpt, AIOAuthService.shared.isLoggedIn() {
            return .chatgpt
        }
        if clearedProvider != .openaiAPI, hasUsableOpenAIAPIKey() {
            return .openaiAPI
        }
        if clearedProvider != .anthropic, hasAPIKey(for: .anthropic) {
            return .anthropic
        }
        if clearedProvider != .ollama, currentConfiguration.providerType == .ollama {
            return .ollama
        }

        return .openaiAPI
    }

    private func hasUsableOpenAIAPIKey() -> Bool {
        guard let currentKey = normalizedOptional(AIKeychainService.shared.getAPIKey(for: .openaiAPI)) else {
            return false
        }

        if let derivedKey = normalizedOptional(AIOAuthService.shared.chatGPTDerivedOpenAIAPIKey()),
           currentKey == derivedKey {
            return false
        }

        return true
    }

    private func hasAPIKey(for provider: AIProviderType) -> Bool {
        normalizedOptional(AIKeychainService.shared.getAPIKey(for: provider)) != nil
    }

    private func removeStoredDefaults(_ keys: [PrefKey]) {
        for key in keys {
            UserDefaults.standard.removeObject(forKey: key.rawValue)
        }
    }

    private func normalized(_ value: String, fallback: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    private func normalizedOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func compactDictionary(_ dictionary: [String: Any?]) -> [String: Any] {
        dictionary.reduce(into: [:]) { partialResult, element in
            if let value = element.value {
                partialResult[element.key] = value
            }
        }
    }
}
