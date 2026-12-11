// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// The same URL normalization is used for discovery and inference.
enum AIEndpoint {
    static func url(baseURL: String, path: String, ollama: Bool = false) throws -> URL {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw AIProviderError.invalidBaseURL(baseURL)
        }
        var basePath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let suffixes = ollama ? ["api/tags", "api/chat", "api", "v1"] : ["chat/completions", "responses", "models"]
        for suffix in suffixes where basePath == suffix || basePath.hasSuffix("/" + suffix) {
            basePath = String(basePath.dropLast(suffix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            break
        }
        if !ollama && basePath.isEmpty { basePath = "v1" }
        components.path = "/" + ([basePath, path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))].filter { !$0.isEmpty }.joined(separator: "/"))
        guard let url = components.url else { throw AIProviderError.invalidBaseURL(baseURL) }
        return url
    }
}

struct AIModelDiscovery: Sendable {
    let session: URLSession

    init(session: URLSession = AIHTTPRedirectDelegate.sharedSession) {
        self.session = session
    }

    func models(provider: AIProviderType, baseURL: String, apiKey: String, localClient: LocalAIClient = .ollama) async throws -> [String] {
        let nativeOllama = provider == .ollama && localClient == .ollama
        let normalizedBase: String
        if provider == .anthropic {
            _ = try AIEndpoint.url(baseURL: baseURL, path: "models")
            normalizedBase = try AIProviderHTTP.makeAnthropicMessagesURL(baseURL: baseURL).deletingLastPathComponent().absoluteString
        } else {
            normalizedBase = baseURL
        }
        let url = try AIEndpoint.url(baseURL: normalizedBase, path: nativeOllama ? "api/tags" : "models", ollama: nativeOllama)
        var ids = Set<String>()
        var afterID: String?
        // Anthropic paginates; other compatible servers normally return a single list.
        repeat {
            try Task.checkCancellation()
            var pageURL = url
            if provider == .anthropic {
                var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
                components.queryItems = [URLQueryItem(name: "limit", value: "1000")]
                if let afterID { components.queryItems?.append(URLQueryItem(name: "after_id", value: afterID)) }
                pageURL = components.url!
            }
            var request = URLRequest(url: pageURL)
            request.timeoutInterval = 10
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if provider == .anthropic {
                request.setValue(key, forHTTPHeaderField: "x-api-key")
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            } else if !key.isEmpty {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AIProviderError.invalidResponse("No HTTP response")
            }
            guard (200..<300).contains(http.statusCode) else {
                throw AIProviderError.httpStatus(http.statusCode, AIProviderHTTP.stringBody(data))
            }
            let payload = try AIProviderHTTP.decodeJSONDictionary(data)
            guard let models = payload[nativeOllama ? "models" : "data"] as? [[String: Any]] else {
                throw AIProviderError.invalidResponse(NSLocalizedString("无法获取模型列表。请检查 API 地址和服务类型。", comment: "AI discovery: invalid model list"))
            }
            for model in models {
                let raw = nativeOllama ? (model["name"] as? String ?? model["model"] as? String) : model["id"] as? String
                guard let id = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
                    throw AIProviderError.invalidResponse(NSLocalizedString("无法获取模型列表。请检查 API 地址和服务类型。", comment: "AI discovery: invalid model list"))
                }
                ids.insert(id)
            }
            if provider == .anthropic, payload["has_more"] as? Bool == true {
                guard let lastID = payload["last_id"] as? String, !lastID.isEmpty, lastID != afterID else {
                    throw AIProviderError.invalidResponse("The list of models repeats a page")
                }
                afterID = lastID
            } else {
                afterID = nil
            }
        } while afterID != nil
        return ids.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
