// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// How much models read and write and whether they see pictures, for services that say so, and what
/// Deck found out for the others.
nonisolated enum AIModelLimits {
    nonisolated(unsafe) private static var learned: [String: Int] = [:]
    /// Models that refused a picture.
    nonisolated(unsafe) private static var blind: Set<String> = []
    private static let lock = NSLock()

    /// The context window of a provider's current model: what a refused request taught, what the
    /// service lists, or `usual`.
    static func window(of provider: AIProviderType, model: String, usual: Int) -> Int {
        lock.withLock { learned[key(provider, model)] } ?? info(provider, model)?.contextWindow ?? usual
    }

    /// The longest answer a model writes, as far as its service lists that.
    static func longestAnswer(of provider: AIProviderType, model: String) -> Int? {
        info(provider, model)?.longestAnswer
    }

    static func learn(window: Int, of provider: AIProviderType, model: String) {
        lock.withLock { learned[key(provider, model)] = window }
    }

    /// Whether a model is sent pictures. One that is not gets the text in them.
    @MainActor
    static func seesPictures(_ provider: AIProviderType, model: String) -> Bool {
        if lock.withLock({ blind.contains(key(provider, model)) }) { return false }
        if let said = info(provider, model)?.seesPictures { return said }
        switch provider {
        case .claude, .cursor, .gemini, .chatgpt, .anthropic: return true
        case .openaiAPI where AIProviderConfiguration.isOfficialOpenAIBaseURL(AIProviderConfiguration.fromUserDefaults().openAIBaseURL):
            return AIModelCatalog.openAISeesPictures(model)
        case .openaiAPI, .openRouter, .compatible, .ollama: return AIModelCatalog.namesSight(model)
        }
    }

    static func learnBlindness(of provider: AIProviderType, model: String) {
        lock.withLock { _ = blind.insert(key(provider, model)) }
    }

    private static func info(_ provider: AIProviderType, _ model: String) -> AIModelInfo? {
        AIModelCatalogCache.models(for: provider).first { $0.id == model }
    }

    private static func key(_ provider: AIProviderType, _ model: String) -> String {
        "\(provider.rawValue) \(model)"
    }
}

extension AIProviderError {
    /// Whether a request was refused because of the pictures in it.
    var isAboutPictures: Bool {
        guard case .httpStatus(let code, let body) = self, [400, 404, 415, 422, 500].contains(code) else { return false }
        let text = body.lowercased()
        return ["image", "vision", "multimodal", "multi-modal", "modalit"].contains(where: text.contains)
    }

    /// What the model reads at most, when the request was refused for being longer than that. A
    /// service that does not say the number gets half of what was `assumed`.
    func window(assumed: Int) -> Int? {
        let text: String
        switch self {
        case .httpStatus(_, let body): text = body.lowercased()
        case .invalidResponse(let reason), .service(let reason): text = reason.lowercased()
        default: return nil
        }
        let signs = [
            "context length", "context_length", "context window", "context size", "context limit", "maximum context",
            "prompt is too long", "input is too long", "too many tokens", "maximum prompt length", "token limit"
        ]
        guard signs.contains(where: text.contains) else { return nil }
        let numbers = text.replacingOccurrences(of: #"(?<=\d),(?=\d{3})"#, with: "", options: .regularExpression)
            .split { !$0.isNumber }.compactMap { Int($0) }
        return numbers.filter { $0 >= 1_024 && $0 < assumed }.min() ?? assumed / 2
    }
}
