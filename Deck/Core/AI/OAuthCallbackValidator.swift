// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Pure request validation for the local ChatGPT OAuth callback listener.
// Rejects unauthenticated noise without terminating an in-flight sign-in.

import Foundation

nonisolated enum OAuthCallbackRequestDecision: Equatable, Sendable {
    case rejectConnection(status: String, body: String, htmlFailure: Bool)
    case completeWithCode(String)
    case completeWithProviderError(String)
}

nonisolated enum OAuthCallbackValidator {
    static func evaluate(requestData: Data, expectedState: String) -> OAuthCallbackRequestDecision {
        guard let request = String(data: requestData, encoding: .utf8) else {
            return .rejectConnection(status: "400 Bad Request", body: "Bad Request", htmlFailure: false)
        }
        let lines = request.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return .rejectConnection(status: "400 Bad Request", body: "Bad Request", htmlFailure: false)
        }

        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count >= 2 else {
            return .rejectConnection(status: "400 Bad Request", body: "Bad Request", htmlFailure: false)
        }

        let method = String(parts[0])
        guard method == "GET" else {
            return .rejectConnection(status: "405 Method Not Allowed", body: "Method Not Allowed", htmlFailure: false)
        }

        // Require a loopback Host header (DNS rebinding guard).
        var sawHostHeader = false
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let headerName = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            if headerName == "host" {
                sawHostHeader = true
                let rawHost = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                guard isAllowedLoopbackHost(rawHost) else {
                    return .rejectConnection(status: "400 Bad Request", body: "Invalid Host", htmlFailure: false)
                }
            }
        }
        guard sawHostHeader else {
            return .rejectConnection(status: "400 Bad Request", body: "Missing Host", htmlFailure: false)
        }

        let rawPath = String(parts[1])
        guard rawPath.hasPrefix("/"),
              let url = URL(string: "http://localhost\(rawPath)"),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .rejectConnection(status: "400 Bad Request", body: "Bad Request", htmlFailure: false)
        }

        guard components.path == "/auth/callback" else {
            return .rejectConnection(status: "404 Not Found", body: "Not Found", htmlFailure: false)
        }

        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            // Match codex-rs: for duplicate keys the last value wins.
            query[item.name] = item.value ?? ""
        }

        guard let providedState = query["state"],
              !expectedState.isEmpty,
              constantTimeEquals(providedState, expectedState) else {
            // Never abort the active sign-in on an unauthenticated / state-mismatched probe (D18).
            return .rejectConnection(status: "400 Bad Request", body: "State mismatch", htmlFailure: true)
        }

        if let error = query["error"], !error.isEmpty {
            return .completeWithProviderError(error)
        }
        guard let code = query["code"], !code.isEmpty else {
            return .completeWithProviderError("no authorization code")
        }
        return .completeWithCode(code)
    }

    static func isAllowedLoopbackHost(_ rawHost: String) -> Bool {
        let lower = rawHost.lowercased()
        if lower.hasPrefix("[::1]") {
            let suffix = lower.dropFirst(5)
            return suffix.isEmpty || (suffix.hasPrefix(":") && UInt16(suffix.dropFirst()) != nil)
        }
        let hostPart: Substring
        if let colon = lower.lastIndex(of: ":") {
            let portPart = lower[lower.index(after: colon)...]
            guard UInt16(portPart) != nil else { return false }
            hostPart = lower[..<colon]
        } else {
            hostPart = lower[...]
        }
        return hostPart == "localhost" || hostPart == "127.0.0.1"
    }

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        let maxLen = max(a.count, b.count)
        var diff: UInt8 = a.count == b.count ? 0 : 1
        for index in 0..<maxLen {
            let lhsByte: UInt8 = index < a.count ? a[index] : 0
            let rhsByte: UInt8 = index < b.count ? b[index] : 0
            diff |= lhsByte ^ rhsByte
        }
        return diff == 0
    }
}
