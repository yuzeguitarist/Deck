// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Reads a provider's model list from the provider.
enum AIModelLister {
    static func models(for provider: AIProviderType) async throws -> [AIModelInfo] {
        switch provider {
        case .claude:
            return AIModelCatalog.claudeCode
        case .chatgpt:
            return try await ChatGPTProvider.subscriptionModels()
        case .cursor:
            guard let executable = await AgentCLI.locate(.cursor),
                  let output = await AgentCLI.run(executable, ["models"], timeout: 30) else { return [] }
            return AIModelCatalog.cursorModels(output.text)
        case .gemini:
            guard let executable = await AgentCLI.locate(.antigravity),
                  let output = await AgentCLI.run(executable, ["models"], timeout: 45) else { return [] }
            return AIModelCatalog.antigravityModels(output.text)
        case .anthropic:
            let configuration = AIProviderConfiguration.fromUserDefaults()
            let key = AIKeychainService.shared.getAPIKey(for: .anthropic) ?? ""
            let base = try AIProviderHTTP.makeAnthropicMessagesURL(baseURL: configuration.anthropicBaseURL).deletingLastPathComponent()
            var components = URLComponents(url: base.appendingPathComponent("models"), resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "limit", value: "1000")]
            guard let url = components?.url else { throw AIProviderError.invalidBaseURL(configuration.anthropicBaseURL) }
            var request = URLRequest(url: url)
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            return AIModelCatalog.anthropicModels(try await fetch(request))
        case .openaiAPI:
            let configuration = AIProviderConfiguration.fromUserDefaults()
            var request = URLRequest(url: try AIEndpoint.url(baseURL: configuration.openAIBaseURL, path: "models"))
            if let key = AIKeychainService.shared.getAPIKey(for: .openaiAPI), !key.isEmpty {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            return AIModelCatalog.openAICompatibleModels(
                try await fetch(request),
                chatOnly: AIProviderConfiguration.isOfficialOpenAIBaseURL(configuration.openAIBaseURL)
            )
        case .compatible:
            let key = AIKeychainService.shared.getAPIKey(for: .compatible) ?? ""
            var request = URLRequest(url: try AIEndpoint.url(baseURL: AIProviderConfiguration.fromUserDefaults().compatibleBaseURL, path: "models"))
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            return AIModelCatalog.openAICompatibleModels(try await fetch(request), chatOnly: false)
        case .openRouter:
            let request = URLRequest(url: URL(string: AIProviderConfiguration.openRouterBaseURL + "/models")!)
            return AIModelCatalog.openRouterModels(try await fetch(request))
        case .ollama:
            let configuration = AIProviderConfiguration.fromUserDefaults()
            let native = configuration.localAIClient == .ollama
            var request = URLRequest(url: try AIEndpoint.url(baseURL: configuration.ollamaBaseURL, path: native ? "api/tags" : "models", ollama: native))
            if let key = AIKeychainService.shared.getAPIKey(for: .ollama), !key.isEmpty {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            let data = try await fetch(request)
            guard native else { return AIModelCatalog.openAICompatibleModels(data, chatOnly: false) }
            return await withOllamaDetails(AIModelCatalog.ollamaModels(data), request: request, baseURL: configuration.ollamaBaseURL)
        }
    }

    /// Ollama says how much a model reads, and whether it sees pictures, only when asked about that model.
    private static func withOllamaDetails(_ models: [AIModelInfo], request: URLRequest, baseURL: String) async -> [AIModelInfo] {
        guard let url = try? AIEndpoint.url(baseURL: baseURL, path: "api/show", ollama: true) else { return models }
        return await withTaskGroup(of: (Int, Data?).self) { group in
            for (index, model) in models.enumerated() {
                var request = request
                request.url = url
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try? JSONEncoder().encode(["model": model.id])
                let asked = request
                group.addTask { (index, try? await fetch(asked)) }
            }
            var models = models
            for await (index, details) in group {
                models[index].contextWindow = details.flatMap(AIModelCatalog.ollamaWindow)
                models[index].seesPictures = details.flatMap(AIModelCatalog.ollamaSeesPictures)
            }
            return models
        }
    }

    private static func fetch(_ request: URLRequest) async throws -> Data {
        var request = request
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await AIHTTPRedirectDelegate.sharedSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIProviderError.invalidResponse("No HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AIProviderError.httpStatus(http.statusCode, AIProviderHTTP.stringBody(data))
        }
        return data
    }
}
