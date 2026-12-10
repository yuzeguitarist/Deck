// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Network

nonisolated final class OAuthCallbackServer: @unchecked Sendable {
    enum CallbackResult: Sendable {
        case code(String)
        case cancelled
        case failed(String)
    }

    private enum OAuthPageState {
        case success
        case cancelled
        case failed
    }

    private let expectedState: String
    private let languageCode: String
    private let localizedBundle: Bundle?
    private let queue = DispatchQueue(label: "com.deck.ai.oauth.callback")
    private let lock = NSLock()

    private var listener: NWListener?
    private var callbackContinuation: CheckedContinuation<CallbackResult, Never>?
    private var terminalResult: CallbackResult?

    init(expectedState: String, languageCode: String) {
        self.expectedState = expectedState
        self.languageCode = languageCode
        if let path = Bundle.main.path(forResource: languageCode, ofType: "lproj") {
            self.localizedBundle = Bundle(path: path)
        } else {
            self.localizedBundle = nil
        }
    }

    func start(preferredPort: UInt16) async throws -> UInt16 {
        if let explicit = NWEndpoint.Port(rawValue: preferredPort) {
            if let port = try? await startListening(on: explicit) {
                return port
            }
        }
        return try await startListening(on: nil)
    }

    func waitForCallback(timeout: TimeInterval) async throws -> CallbackResult {
        let result = await withTaskGroup(of: CallbackResult.self) { group in
            group.addTask { await self.awaitResult() }
            group.addTask {
                let duration = max(1, Int(timeout))
                try? await Task.sleep(nanoseconds: UInt64(duration) * 1_000_000_000)
                return .failed("timed out")
            }
            let first = await group.next() ?? .failed("interrupted")
            group.cancelAll()
            return first
        }

        if case .failed = result {
            stop()
        }
        return result
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    func cancelFromDeck() {
        finish(.cancelled)
    }

    private func startListening(on port: NWEndpoint.Port?) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        // The browser that signs in runs on this Mac: no other machine may reach the callback.
        parameters.acceptLocalOnly = true

        let listener = try {
            if let port {
                return try NWListener(using: parameters, on: port)
            }
            return try NWListener(using: parameters)
        }()

        self.listener = listener
        listener.newConnectionHandler = Self.makeNewConnectionHandler(for: self)

        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = Self.makeStateUpdateHandler(
                listener: listener,
                continuation: continuation
            )

            listener.start(queue: queue)
        }
    }

    private static func makeNewConnectionHandler(
        for server: OAuthCallbackServer
    ) -> @Sendable (NWConnection) -> Void {
        { [weak server] connection in
            let connectionBox = UncheckedSendable(connection)
            Task { @MainActor [weak server, connectionBox] in
                server?.handle(connectionBox.value)
            }
        }
    }

    private static func makeStateUpdateHandler(
        listener: NWListener,
        continuation: CheckedContinuation<UInt16, Error>
    ) -> @Sendable (NWListener.State) -> Void {
        let listenerBox = UncheckedSendable(listener)
        let continuationBox = UncheckedSendable(continuation)
        return { state in
            switch state {
            case .ready:
                listenerBox.value.stateUpdateHandler = nil
                let resolvedPort = listenerBox.value.port?.rawValue ?? 0
                if resolvedPort == 0 {
                    continuationBox.value.resume(throwing: AIOAuthError.authorizationFailed("invalid callback port"))
                } else {
                    continuationBox.value.resume(returning: resolvedPort)
                }
            case .failed(let error):
                listenerBox.value.stateUpdateHandler = nil
                continuationBox.value.resume(throwing: error)
            case .cancelled:
                listenerBox.value.stateUpdateHandler = nil
                continuationBox.value.resume(throwing: AIOAuthError.authorizationFailed("the callback server was cancelled"))
            default:
                break
            }
        }
    }

    private func awaitResult() async -> CallbackResult {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let terminalResult {
                lock.unlock()
                continuation.resume(returning: terminalResult)
                return
            }
            callbackContinuation = continuation
            lock.unlock()
        }
    }

    private func finish(_ result: CallbackResult) {
        lock.lock()
        if terminalResult != nil {
            lock.unlock()
            return
        }
        terminalResult = result
        let continuation = callbackContinuation
        callbackContinuation = nil
        lock.unlock()

        continuation?.resume(returning: result)
        stop()
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil {
                self.sendResponse(on: connection, status: "400 Bad Request", body: "Bad Request")
                self.finish(.failed("the callback was not received"))
                return
            }

            var current = buffer
            if let data, !data.isEmpty {
                current.append(data)
            }

            if current.count > 64 * 1024 {
                self.sendResponse(on: connection, status: "413 Payload Too Large", body: "Too Large")
                self.finish(.failed("the callback is too large"))
                return
            }

            if current.range(of: Data("\r\n\r\n".utf8)) != nil || isComplete {
                self.handleRequestData(current, connection: connection)
                return
            }
            self.receive(on: connection, buffer: current)
        }
    }

    private func handleRequestData(_ data: Data, connection: NWConnection) {
        guard let request = String(data: data, encoding: .utf8),
              let requestLine = request.components(separatedBy: "\r\n").first,
              !requestLine.isEmpty else {
            sendResponse(on: connection, status: "400 Bad Request", body: "Bad Request")
            finish(.failed("the callback is malformed"))
            return
        }

        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendResponse(on: connection, status: "400 Bad Request", body: "Bad Request")
            finish(.failed("the callback is malformed"))
            return
        }

        let rawPath = String(parts[1])
        guard let url = URL(string: "http://localhost\(rawPath)"),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            sendResponse(on: connection, status: "400 Bad Request", body: "Bad Request")
            finish(.failed("the parameters of the callback are malformed"))
            return
        }

        switch components.path {
        case "/cancel":
            sendResponse(
                on: connection,
                status: "200 OK",
                contentType: "text/html; charset=utf-8",
                body: statusPageHTML(for: .cancelled)
            )
            finish(.cancelled)
        case "/auth/callback":
            var query: [String: String] = [:]
            for item in components.queryItems ?? [] {
                // Match codex-rs: for duplicate keys the last value wins
                query[item.name] = item.value ?? ""
            }
            guard query["state"] == expectedState else {
                sendResponse(
                    on: connection,
                    status: "400 Bad Request",
                    contentType: "text/html; charset=utf-8",
                    body: statusPageHTML(for: .failed)
                )
                finish(.failed("the state does not match"))
                return
            }
            if let error = query["error"], !error.isEmpty {
                sendResponse(
                    on: connection,
                    status: "400 Bad Request",
                    contentType: "text/html; charset=utf-8",
                    body: statusPageHTML(for: .failed)
                )
                finish(.failed(error))
                return
            }
            guard let code = query["code"], !code.isEmpty else {
                sendResponse(
                    on: connection,
                    status: "400 Bad Request",
                    contentType: "text/html; charset=utf-8",
                    body: statusPageHTML(for: .failed)
                )
                finish(.failed("no authorization code"))
                return
            }
            sendResponse(
                on: connection,
                status: "200 OK",
                contentType: "text/html; charset=utf-8",
                body: statusPageHTML(for: .success)
            )
            finish(.code(code))
        default:
            sendResponse(on: connection, status: "404 Not Found", body: "Not Found")
        }
    }

    private func sendResponse(
        on connection: NWConnection,
        status: String,
        contentType: String = "text/plain; charset=utf-8",
        body: String
    ) {
        let bodyData = Data(body.utf8)
        let header = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(bodyData.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        var payload = Data(header.utf8)
        payload.append(bodyData)

        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func statusPageHTML(for state: OAuthPageState) -> String {
        let pageTitle = htmlEscaped(localized("登录 ChatGPT"))
        let openDeckButton = htmlEscaped(localized("打开 Deck"))
        let hint = htmlEscaped(localized("你可以关闭此页面。"))

        let icon: String
        let title: String
        let subtitle: String

        switch state {
        case .success:
            icon = "✓"
            title = localized("已登录")
            subtitle = localized("返回 Deck 以继续。")
        case .cancelled:
            icon = "×"
            title = localized("登录已取消")
            subtitle = localized("若要重新登录，请返回 Deck。")
        case .failed:
            icon = "!"
            title = localized("无法登录")
            subtitle = localized("请返回 Deck 并重试。")
        }

        let escapedTitle = htmlEscaped(title)
        let escapedSubtitle = htmlEscaped(subtitle)

        return """
        <!doctype html>
        <html lang="\(languageCode)">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>\(pageTitle)</title>
          <style>
            :root {
              color-scheme: light dark;
              --bg: #f7f7f7;
              --card: #ffffff;
              --text: #101010;
              --subtext: #5a5a5a;
              --border: #dcdcdc;
              --button-bg: #111111;
              --button-text: #ffffff;
            }
            @media (prefers-color-scheme: dark) {
              :root {
                --bg: #0f0f0f;
                --card: #171717;
                --text: #f3f3f3;
                --subtext: #b7b7b7;
                --border: #323232;
                --button-bg: #f3f3f3;
                --button-text: #111111;
              }
            }
            * { box-sizing: border-box; }
            body {
              margin: 0;
              min-height: 100vh;
              display: grid;
              place-items: center;
              padding: 20px;
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", Helvetica, Arial, sans-serif;
              background:
                radial-gradient(circle at top, rgba(127,127,127,0.10), transparent 55%),
                var(--bg);
              color: var(--text);
            }
            .card {
              width: min(520px, 92vw);
              border: 1px solid var(--border);
              border-radius: 18px;
              background: var(--card);
              padding: 34px 28px;
              text-align: center;
              box-shadow: 0 16px 40px rgba(0, 0, 0, 0.08);
            }
            .icon {
              width: 56px;
              height: 56px;
              margin: 0 auto 18px;
              border: 1px solid var(--border);
              border-radius: 999px;
              display: grid;
              place-items: center;
              font-size: 28px;
              font-weight: 600;
            }
            h1 {
              margin: 0 0 10px;
              font-size: 26px;
              line-height: 1.2;
              letter-spacing: 0.01em;
            }
            p {
              margin: 0;
              line-height: 1.6;
              font-size: 15px;
              color: var(--subtext);
            }
            .hint {
              margin-top: 10px;
              font-size: 13px;
            }
            .actions {
              margin-top: 24px;
              display: flex;
              justify-content: center;
            }
            button {
              appearance: none;
              border: 0;
              border-radius: 999px;
              padding: 10px 18px;
              font-size: 13px;
              font-weight: 600;
              background: var(--button-bg);
              color: var(--button-text);
              cursor: pointer;
              transition: transform 0.12s ease, opacity 0.12s ease;
            }
            button:hover { opacity: 0.9; }
            button:active { transform: scale(0.98); }
          </style>
        </head>
        <body>
          <main class="card" role="main" aria-live="polite">
            <div class="icon">\(icon)</div>
            <h1>\(escapedTitle)</h1>
            <p>\(escapedSubtitle)</p>
            <p class="hint">\(hint)</p>
            <div class="actions">
              <button type="button" onclick="window.location.href='deck://';">\(openDeckButton)</button>
            </div>
          </main>
        </body>
        </html>
        """
    }

    private func localized(_ key: String) -> String {
        if let localizedBundle {
            let value = localizedBundle.localizedString(forKey: key, value: key, table: nil)
            if value != key {
                return value
            }
        }
        return NSLocalizedString(key, comment: "OAuth callback localized text")
    }

    private func htmlEscaped(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
