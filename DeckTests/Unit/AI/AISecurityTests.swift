// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@Suite("AI & OAuth Security")
struct AISecurityTests {
    // MARK: - AI-01: Web Search Trust & Redirect Canonicalization

    @Test("Web search runs seamlessly before private data or when grounded in user prompt, and prompts on leaked tokens")
    func webSearchTrustPolicy() {
        var trust = AIWebTrust()
        trust.readMessage("Search Swift 6 concurrency documentation")
        #expect(!trust.asks(beforeSearching: "Swift 6 concurrency documentation"))

        // Once private content enters the chat, user-authored queries remain seamless.
        trust.sawPrivate()
        #expect(!trust.asks(beforeSearching: "Swift 6 concurrency documentation"))
        #expect(!trust.asks(beforeSearching: "Swift concurrency"))

        // Exfiltrating a secret from clipboard/files must prompt for approval.
        #expect(trust.asks(beforeSearching: "sk-live-secret-token-998877"))
        #expect(trust.asks(beforeSearching: "Swift 6 sk-live-secret-token-998877"))

        // Long pasted messages count as private content and do not whitelist embedded secrets for search.
        var pastedTrust = AIWebTrust()
        let pastedDoc = String(repeating: "confidential contract text ", count: 30) + "secret_key_xyz987"
        pastedTrust.readMessage(pastedDoc)
        #expect(pastedTrust.hasSeenPrivate)
        #expect(pastedTrust.asks(beforeSearching: "secret_key_xyz987"))

        // User-authored prompts longer than 400 chars (e.g. Smart Rules) keep authored search terms
        // while still requiring approval for queries derived from private clipboard content.
        var ruleTrust = AIWebTrust()
        let longRulePrompt = String(repeating: "Summarize Swift release notes and API changes cleanly. ", count: 12)
            + "Check https://swift.org/blog/ for details."
        #expect(longRulePrompt.count > 400)
        ruleTrust.sawPrivate()
        ruleTrust.trustAuthorPrompt(longRulePrompt)
        #expect(ruleTrust.hasSeenPrivate)
        #expect(!ruleTrust.asks(beforeSearching: "Swift release notes"))
        #expect(!ruleTrust.asks(before: "https://swift.org/blog/"))
        #expect(ruleTrust.asks(beforeSearching: "clipboard_secret_token_4455"))
    }

    @Test("Canonical same-host redirect policy blocks cross-host, scheme downgrade, port changes, and query-injecting redirects")
    func canonicalRedirectPolicy() {
        let source = URL(string: "https://example.com/docs/page")!
        #expect(AIWebTrust.isSameHostCanonicalRedirect(from: source, to: URL(string: "https://www.example.com/docs/page/")!))
        #expect(AIWebTrust.isSameHostCanonicalRedirect(from: URL(string: "http://example.com/a")!, to: URL(string: "https://example.com/a")!))
        #expect(!AIWebTrust.isSameHostCanonicalRedirect(from: source, to: URL(string: "http://example.com/docs/page")!))
        #expect(!AIWebTrust.isSameHostCanonicalRedirect(from: source, to: URL(string: "https://example.com:8443/docs/page")!))
        #expect(!AIWebTrust.isSameHostCanonicalRedirect(from: source, to: URL(string: "https://evil.example.net/steal")!))
        #expect(!AIWebTrust.isSameHostCanonicalRedirect(from: source, to: URL(string: "https://example.com/docs/page?leak=secret")!))
    }

    // MARK: - AI-03: Provider HTTP Redirect Policy

    @Test("Provider redirect policy blocks HTTPS downgrade and strips credentials cross-origin")
    func providerRedirectPolicy() {
        let origin = URL(string: "https://api.openai.com/v1/responses")!

        // Same-origin redirect keeps auth headers.
        var sameOriginReq = URLRequest(url: URL(string: "https://api.openai.com/v1/responses/")!)
        sameOriginReq.setValue("Bearer sk-test", forHTTPHeaderField: "Authorization")
        sameOriginReq.setValue("acct-123", forHTTPHeaderField: "ChatGPT-Account-ID")
        sameOriginReq.setValue("application/json", forHTTPHeaderField: "Accept")
        let kept = AIHTTPRedirectPolicy.sanitizedRedirectRequest(from: origin, to: sameOriginReq)
        #expect(kept?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        #expect(kept?.value(forHTTPHeaderField: "ChatGPT-Account-ID") == "acct-123")

        // HTTPS -> HTTP downgrade is blocked outright.
        let downgradeReq = URLRequest(url: URL(string: "http://api.openai.com/v1/responses")!)
        #expect(AIHTTPRedirectPolicy.sanitizedRedirectRequest(from: origin, to: downgradeReq) == nil)

        // Cross-origin redirect strips every credential header regardless of case.
        var crossHostReq = URLRequest(url: URL(string: "https://cdn.attacker.example/hook")!)
        crossHostReq.setValue("Bearer sk-test", forHTTPHeaderField: "authorization")
        crossHostReq.setValue("ant-key", forHTTPHeaderField: "X-API-Key")
        crossHostReq.setValue("acct-123", forHTTPHeaderField: "ChatGPT-Account-ID")
        crossHostReq.setValue("sid=1", forHTTPHeaderField: "Cookie")
        crossHostReq.setValue("application/json", forHTTPHeaderField: "Accept")
        let stripped = AIHTTPRedirectPolicy.sanitizedRedirectRequest(from: origin, to: crossHostReq)
        #expect(stripped != nil)
        #expect(stripped?.value(forHTTPHeaderField: "authorization") == nil)
        #expect(stripped?.value(forHTTPHeaderField: "X-API-Key") == nil)
        #expect(stripped?.value(forHTTPHeaderField: "ChatGPT-Account-ID") == nil)
        #expect(stripped?.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(stripped?.value(forHTTPHeaderField: "Accept") == "application/json")

        // Cross-port redirect on same host also strips credentials.
        var crossPortReq = URLRequest(url: URL(string: "https://api.openai.com:8443/v1/responses")!)
        crossPortReq.setValue("Bearer sk-test", forHTTPHeaderField: "Authorization")
        let strippedPort = AIHTTPRedirectPolicy.sanitizedRedirectRequest(from: origin, to: crossPortReq)
        #expect(strippedPort?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    // MARK: - D18: OAuth Callback Validator

    @Test("OAuth callback rejects /cancel, bad methods, bad Host, and wrong state without aborting login")
    func oauthCallbackValidation() {
        let state = "expected-random-state-value-123456"

        // /cancel must be 404 rejectConnection (never aborts active sign-in).
        let cancelReq = Data("GET /cancel HTTP/1.1\r\nHost: localhost:1455\r\n\r\n".utf8)
        #expect(OAuthCallbackValidator.evaluate(requestData: cancelReq, expectedState: state)
            == .rejectConnection(status: "404 Not Found", body: "Not Found", htmlFailure: false))

        // Non-GET rejected with 405 without aborting.
        let postReq = Data("POST /auth/callback?state=\(state)&code=abc HTTP/1.1\r\nHost: localhost:1455\r\n\r\n".utf8)
        #expect(OAuthCallbackValidator.evaluate(requestData: postReq, expectedState: state)
            == .rejectConnection(status: "405 Method Not Allowed", body: "Method Not Allowed", htmlFailure: false))

        // Non-loopback or missing Host header (DNS rebinding / HTTP/1.0 bypass) rejected without aborting.
        let badHost = Data("GET /auth/callback?state=\(state)&code=abc HTTP/1.1\r\nHost: evil.com:1455\r\n\r\n".utf8)
        #expect(OAuthCallbackValidator.evaluate(requestData: badHost, expectedState: state)
            == .rejectConnection(status: "400 Bad Request", body: "Invalid Host", htmlFailure: false))

        let missingHost = Data("GET /auth/callback?state=\(state)&code=abc HTTP/1.0\r\n\r\n".utf8)
        #expect(OAuthCallbackValidator.evaluate(requestData: missingHost, expectedState: state)
            == .rejectConnection(status: "400 Bad Request", body: "Missing Host", htmlFailure: false))

        // Wrong state rejected on this connection ONLY without aborting active login.
        let wrongState = Data("GET /auth/callback?state=attacker-state&code=abc HTTP/1.1\r\nHost: 127.0.0.1:1455\r\n\r\n".utf8)
        #expect(OAuthCallbackValidator.evaluate(requestData: wrongState, expectedState: state)
            == .rejectConnection(status: "400 Bad Request", body: "State mismatch", htmlFailure: true))

        // Valid state + code completes login.
        let goodReq = Data("GET /auth/callback?state=\(state)&code=oauth-code-999 HTTP/1.1\r\nHost: localhost:1455\r\n\r\n".utf8)
        #expect(OAuthCallbackValidator.evaluate(requestData: goodReq, expectedState: state)
            == .completeWithCode("oauth-code-999"))

        // Valid state + provider error completes with provider error.
        let providerErr = Data("GET /auth/callback?state=\(state)&error=access_denied HTTP/1.1\r\nHost: [::1]:1455\r\n\r\n".utf8)
        #expect(OAuthCallbackValidator.evaluate(requestData: providerErr, expectedState: state)
            == .completeWithProviderError("access_denied"))
    }

    @Test("OAuth loopback host parser handles IPv4, IPv6, ports, and rejects spoofs")
    func oauthLoopbackHosts() {
        #expect(OAuthCallbackValidator.isAllowedLoopbackHost("localhost"))
        #expect(OAuthCallbackValidator.isAllowedLoopbackHost("LOCALHOST:1455"))
        #expect(OAuthCallbackValidator.isAllowedLoopbackHost("127.0.0.1"))
        #expect(OAuthCallbackValidator.isAllowedLoopbackHost("127.0.0.1:1455"))
        #expect(OAuthCallbackValidator.isAllowedLoopbackHost("[::1]"))
        #expect(OAuthCallbackValidator.isAllowedLoopbackHost("[::1]:1455"))
        #expect(!OAuthCallbackValidator.isAllowedLoopbackHost("localhost.evil.com"))
        #expect(!OAuthCallbackValidator.isAllowedLoopbackHost("127.0.0.1.evil.com:1455"))
        #expect(!OAuthCallbackValidator.isAllowedLoopbackHost("localhost:99999"))
        #expect(!OAuthCallbackValidator.isAllowedLoopbackHost("[::1]evil"))
    }

    // MARK: - CLI-11: Bounded AgentLineBuffer

    @Test("AgentLineBuffer discards oversized lines without unbounded memory growth and recovers on next newline")
    func agentLineBufferCapsOversizedLines() {
        var buffer = AgentLineBuffer(maxLineBytes: 64)
        let oversized = Data(repeating: UInt8(ascii: "A"), count: 100)
        #expect(buffer.append(oversized).isEmpty)

        // Continuation of the same oversized line followed by newline + valid line.
        let tailAndNext = Data("BBBB\n{\"ok\":true}\n".utf8)
        let lines = buffer.append(tailAndNext)
        #expect(lines == [Data("{\"ok\":true}".utf8)])
    }
}
