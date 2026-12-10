// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Strips credentials on cross-origin HTTP redirects and blocks HTTPS-to-HTTP downgrades
// for AI provider API requests.

import Foundation

nonisolated enum AIHTTPRedirectPolicy {
    private static let sensitiveHeaderNames: Set<String> = [
        "authorization",
        "proxy-authorization",
        "x-api-key",
        "api-key",
        "chatgpt-account-id",
        "cookie"
    ]

    /// Evaluates an HTTP redirect for an authenticated AI provider request.
    /// Returns nil when redirecting from HTTPS to plain HTTP; strips credential headers
    /// whenever scheme, host, or effective port changes.
    static func sanitizedRedirectRequest(from originalURL: URL?, to request: URLRequest) -> URLRequest? {
        guard let nextURL = request.url,
              let nextScheme = nextURL.scheme?.lowercased(),
              nextScheme == "http" || nextScheme == "https" else {
            return nil
        }

        if let originalURL,
           originalURL.scheme?.lowercased() == "https",
           nextScheme != "https" {
            return nil
        }

        guard let originalURL, !isSameOrigin(originalURL, nextURL) else {
            return request
        }

        var sanitized = request
        if let headers = sanitized.allHTTPHeaderFields {
            for key in headers.keys where sensitiveHeaderNames.contains(key.lowercased()) {
                sanitized.setValue(nil, forHTTPHeaderField: key)
            }
        }
        return sanitized
    }

    static func isSameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lhsScheme = lhs.scheme?.lowercased(),
              let rhsScheme = rhs.scheme?.lowercased(),
              lhsScheme == rhsScheme,
              let lhsHost = lhs.host?.lowercased(),
              let rhsHost = rhs.host?.lowercased(),
              lhsHost == rhsHost else {
            return false
        }
        return effectivePort(for: lhs, scheme: lhsScheme) == effectivePort(for: rhs, scheme: rhsScheme)
    }

    private static func effectivePort(for url: URL, scheme: String) -> Int? {
        if let port = url.port { return port }
        switch scheme {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }
}

nonisolated final class AIHTTPRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: AIHTTPRedirectDelegate(), delegateQueue: nil)
    }()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let sourceURL = task.currentRequest?.url ?? task.originalRequest?.url
        completionHandler(AIHTTPRedirectPolicy.sanitizedRedirectRequest(from: sourceURL, to: request))
    }
}
