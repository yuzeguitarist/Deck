// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// ChatGPT OAuth token persistence + OAuth login helper

import AppKit
import CryptoKit
import Foundation
import Network
import Security

struct AIOAuthTokens: Codable, Sendable {
    var accessToken: String
    var refreshToken: String
    var idToken: String?
    var accountId: String?
    var userEmail: String?
    var expiresAt: Date?
    var updatedAt: Date

    var isAccessTokenExpired: Bool {
        guard let expiresAt else { return false }
        // Keep a 5-minute margin to avoid expiring right at the boundary.
        return Date().addingTimeInterval(300) >= expiresAt
    }
}

struct AIOAuthBrowserLoginStart: Sendable {
    let authorizeURL: URL
    let browserOpened: Bool
}

enum AIOAuthError: LocalizedError {
    case notLoggedIn
    case loginCancelled
    case loginInProgress
    case browserOpenFailed
    case authorizationFailed(String)
    case refreshFailed(String)
    case invalidTokenFile

    var errorDescription: String? {
        switch self {
        case .notLoggedIn:
            return NSLocalizedString("ChatGPT 未登录，请先完成登录授权。", comment: "OAuth error: ChatGPT not logged in")
        case .loginCancelled:
            return NSLocalizedString("登录已取消。", comment: "OAuth error: login cancelled")
        case .loginInProgress:
            return NSLocalizedString("登录流程正在进行中，请稍候。", comment: "OAuth error: login in progress")
        case .browserOpenFailed:
            return NSLocalizedString("无法打开浏览器，请手动复制链接登录。", comment: "OAuth error: browser open failed")
        case .authorizationFailed(let reason):
            return String(format: NSLocalizedString("登录失败：%@", comment: "OAuth error: authorization failed"), reason)
        case .refreshFailed(let reason):
            return String(format: NSLocalizedString("刷新登录状态失败：%@", comment: "OAuth error: refresh failed"), reason)
        case .invalidTokenFile:
            return NSLocalizedString("登录状态文件损坏，请重新登录。", comment: "OAuth error: invalid token file")
        }
    }
}

final class AIOAuthService {
    static let shared = AIOAuthService()

    private let issuer = "https://auth.openai.com"
    private let preferredCallbackPort: UInt16 = 1455
    private let clientID: String

    private let fileManager = FileManager.default
    private let session: URLSession
    private let tokenFileURL: URL
    private let lock = NSLock()
    private let loginLock = NSLock()
    private var loginInProgress = false
    private var activeCallbackServer: OAuthCallbackServer?
    private var activeLoginTask: Task<AIOAuthTokens, Error>?
    private var completedLoginResult: CompletedBrowserLoginResult?

    private init(session: URLSession = .shared) {
        self.session = session
        self.clientID = ProcessInfo.processInfo.environment["DECK_CHATGPT_CLIENT_ID"] ?? "app_EMoamEEZ73f0CkXaXp7hrann"
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        self.tokenFileURL = appSupport
            .appendingPathComponent("Deck", isDirectory: true)
            .appendingPathComponent("auth.json")
    }

    func isLoggedIn() -> Bool {
        guard let tokens = loadTokens() else { return false }
        return !tokens.accessToken.isEmpty && !tokens.refreshToken.isEmpty
    }

    func loadTokens() -> AIOAuthTokens? {
        lock.lock()
        defer { lock.unlock() }

        guard fileManager.fileExists(atPath: tokenFileURL.path) else { return nil }
        guard let data = try? Data(contentsOf: tokenFileURL) else { return nil }

        if let auth = try? Self.authDecoder.decode(AuthDotJSON.self, from: data),
           let stored = auth.tokens {
            let idToken = stored.idToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : stored.idToken
            let claims = idToken.flatMap { Self.jwtClaims(from: $0) }
            return AIOAuthTokens(
                accessToken: stored.accessToken,
                refreshToken: stored.refreshToken,
                idToken: idToken,
                accountId: stored.accountId ?? claims?.accountId,
                userEmail: claims?.email,
                expiresAt: Self.jwtExpiry(from: stored.accessToken),
                updatedAt: auth.lastRefresh ?? Date()
            )
        }

        if let legacy = try? Self.legacyDecoder.decode(AIOAuthTokens.self, from: data) {
            return legacy
        }
        return nil
    }

    @discardableResult
    func saveTokens(_ tokens: AIOAuthTokens, apiKey: String? = nil) -> Bool {
        lock.lock()
        defer { lock.unlock() }

        do {
            let parent = tokenFileURL.deletingLastPathComponent()
            if !fileManager.fileExists(atPath: parent.path) {
                try fileManager.createDirectory(
                    at: parent,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } else {
                try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
            }

            let existingAPIKey: String? = {
                guard let data = try? Data(contentsOf: tokenFileURL),
                      let existing = try? Self.authDecoder.decode(AuthDotJSON.self, from: data) else {
                    return nil
                }
                return existing.openAIAPIKey
            }()

            let nextAPIKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? apiKey
                : existingAPIKey

            let auth = AuthDotJSON(
                authMode: "chatgpt",
                openAIAPIKey: nextAPIKey,
                tokens: AuthTokenSet(
                    idToken: tokens.idToken ?? "",
                    accessToken: tokens.accessToken,
                    refreshToken: tokens.refreshToken,
                    accountId: tokens.accountId
                ),
                lastRefresh: tokens.updatedAt
            )

            let data = try Self.authEncoder.encode(auth)
            try data.write(to: tokenFileURL, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFileURL.path)
            return true
        } catch {
            AppLogger.shared.error("AIOAuthService: 保存 auth.json 失败: \(error.localizedDescription)")
            return false
        }
    }

    func clearTokens() {
        lock.lock()
        defer { lock.unlock() }
        if fileManager.fileExists(atPath: tokenFileURL.path) {
            try? fileManager.removeItem(at: tokenFileURL)
        }
    }

    func validAccessToken() async throws -> String {
        guard let tokens = loadTokens() else {
            throw AIOAuthError.notLoggedIn
        }
        if !tokens.isAccessTokenExpired {
            return tokens.accessToken
        }
        let refreshed = try await refreshTokens(tokens, forceRefresh: true)
        guard saveTokens(refreshed) else {
            throw AIOAuthError.refreshFailed("无法写入新的 Token")
        }
        return refreshed.accessToken
    }

    @discardableResult
    func forceRefreshAccessToken() async throws -> String {
        guard let tokens = loadTokens() else {
            throw AIOAuthError.notLoggedIn
        }
        let refreshed = try await refreshTokens(tokens, forceRefresh: true)
        guard saveTokens(refreshed) else {
            throw AIOAuthError.refreshFailed("无法写入新的 Token")
        }
        return refreshed.accessToken
    }

    func currentAccountId() -> String? {
        loadTokens()?.accountId
    }

    func currentUserEmail() -> String? {
        loadTokens()?.userEmail
    }

    func logout() {
        clearTokens()
    }

    func chatGPTDerivedOpenAIAPIKey() -> String? {
        lock.lock()
        defer { lock.unlock() }

        guard fileManager.fileExists(atPath: tokenFileURL.path),
              let data = try? Data(contentsOf: tokenFileURL),
              let auth = try? Self.authDecoder.decode(AuthDotJSON.self, from: data),
              auth.authMode == "chatgpt",
              let key = auth.openAIAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            return nil
        }

        return key
    }

    func clearChatGPTDerivedOpenAIAPIKeyIfNeeded() {
        guard let derivedKey = chatGPTDerivedOpenAIAPIKey(),
              let currentKey = AIKeychainService.shared.getAPIKey(for: .openaiAPI)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              currentKey == derivedKey else {
            return
        }

        AIKeychainService.shared.deleteAPIKey(for: .openaiAPI)
    }

    func cancelCurrentLogin() {
        loginLock.lock()
        let callbackServer = activeCallbackServer
        loginLock.unlock()
        callbackServer?.cancelFromDeck()
    }

    func startBrowserLoginSession(
        openBrowser: Bool = true,
        allowManualBrowserFallback: Bool = false
    ) async throws -> AIOAuthBrowserLoginStart {
        try beginLoginGate()

        let state = Self.randomURLSafeToken(byteCount: 32)
        let pkce = Self.generatePKCEPair()
        let callbackServer = OAuthCallbackServer(
            expectedState: state,
            languageCode: Self.currentAppLanguageCode()
        )

        do {
            setActiveCallbackServer(callbackServer)

            let callbackPort = try await callbackServer.start(preferredPort: preferredCallbackPort)
            guard callbackPort > 0 else {
                throw AIOAuthError.authorizationFailed("无法获取本地回调端口")
            }

            let redirectURI = "http://localhost:\(callbackPort)/auth/callback"
            let authorizeURL = try buildAuthorizeURL(
                redirectURI: redirectURI,
                state: state,
                codeChallenge: pkce.challenge
            )

            let browserOpened: Bool
            if openBrowser {
                browserOpened = await MainActor.run {
                    NSWorkspace.shared.open(authorizeURL)
                }
                if !browserOpened && !allowManualBrowserFallback {
                    throw AIOAuthError.browserOpenFailed
                }
            } else {
                browserOpened = false
            }

            let service = self
            let loginTask = Task<AIOAuthTokens, Error> {
                let finalResult: Result<AIOAuthTokens, AIOAuthError>

                do {
                    let callback = try await callbackServer.waitForCallback(timeout: 300)
                    let authorizationCode: String
                    switch callback {
                    case .code(let code):
                        authorizationCode = code
                    case .cancelled:
                        throw AIOAuthError.loginCancelled
                    case .failed(let message):
                        throw AIOAuthError.authorizationFailed(message)
                    }

                    let response = try await service.exchangeAuthorizationCode(
                        authorizationCode,
                        redirectURI: redirectURI,
                        codeVerifier: pkce.verifier
                    )

                    let claims = response.idToken.flatMap { Self.jwtClaims(from: $0) }
                    let accountId = claims?.accountId
                    let userEmail = claims?.email
                    let expiresAt = response.expiresIn.map { Date().addingTimeInterval($0) }
                        ?? Self.jwtExpiry(from: response.accessToken)

                    let normalized = AIOAuthTokens(
                        accessToken: response.accessToken,
                        refreshToken: response.refreshToken,
                        idToken: response.idToken,
                        accountId: accountId,
                        userEmail: userEmail,
                        expiresAt: expiresAt,
                        updatedAt: Date()
                    )

                    let exchangedAPIKey = try? await service.exchangeAPIKey(usingIDToken: response.idToken)
                    if let exchangedAPIKey {
                        _ = AIKeychainService.shared.setAPIKey(exchangedAPIKey, for: .openaiAPI)
                    }

                    guard service.saveTokens(normalized, apiKey: exchangedAPIKey) else {
                        throw AIOAuthError.invalidTokenFile
                    }

                    finalResult = .success(normalized)
                } catch let error as AIOAuthError {
                    finalResult = .failure(error)
                } catch {
                    finalResult = .failure(.authorizationFailed(error.localizedDescription))
                }

                callbackServer.stop()
                service.finishBrowserLogin(result: finalResult)

                switch finalResult {
                case .success(let tokens):
                    return tokens
                case .failure(let error):
                    throw error
                }
            }

            setActiveLoginTask(loginTask)

            return AIOAuthBrowserLoginStart(
                authorizeURL: authorizeURL,
                browserOpened: browserOpened
            )
        } catch {
            callbackServer.stop()
            clearActiveLoginState()
            if let error = error as? AIOAuthError {
                throw error
            }
            throw AIOAuthError.authorizationFailed(error.localizedDescription)
        }
    }

    @discardableResult
    func startBrowserLogin(openBrowser: Bool = true) async throws -> AIOAuthTokens {
        _ = try await startBrowserLoginSession(
            openBrowser: openBrowser,
            allowManualBrowserFallback: false
        )
        return try await waitForCurrentBrowserLogin()
    }

    func waitForCurrentBrowserLogin() async throws -> AIOAuthTokens {
        if let task = currentLoginTask() {
            return try await task.value
        }

        if let completed = takeCompletedLoginResult() {
            switch completed {
            case .success(let tokens):
                return tokens
            case .failure(let error):
                throw error
            }
        }

        throw AIOAuthError.authorizationFailed("未检测到进行中的登录流程")
    }

    private func refreshTokens(_ tokens: AIOAuthTokens, forceRefresh: Bool) async throws -> AIOAuthTokens {
        guard !tokens.refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIOAuthError.notLoggedIn
        }

        if !forceRefresh && !tokens.isAccessTokenExpired {
            return tokens
        }

        guard let url = URL(string: "\(issuer)/oauth/token") else {
            throw AIOAuthError.refreshFailed("无效的刷新地址")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "grant_type": "refresh_token",
            "refresh_token": tokens.refreshToken,
            "client_id": clientID,
            "scope": "openid profile email"
        ])

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AIOAuthError.refreshFailed("服务器无响应")
            }
            guard (200..<300).contains(http.statusCode) else {
                throw AIOAuthError.refreshFailed(AIProviderHTTP.stringBody(data))
            }

            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw AIOAuthError.invalidTokenFile
            }

            guard let accessToken = json["access_token"] as? String, !accessToken.isEmpty else {
                throw AIOAuthError.refreshFailed("返回缺少 access_token")
            }

            let refreshToken = (json["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tokens.refreshToken
            let idToken = (json["id_token"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tokens.idToken
            let claims = idToken.flatMap { Self.jwtClaims(from: $0) }
            let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? (json["expires_in"] as? Double)
            let expiresAt = expiresIn.map { Date().addingTimeInterval($0) } ?? Self.jwtExpiry(from: accessToken)

            return AIOAuthTokens(
                accessToken: accessToken,
                refreshToken: refreshToken,
                idToken: idToken,
                accountId: claims?.accountId ?? tokens.accountId,
                userEmail: claims?.email ?? tokens.userEmail,
                expiresAt: expiresAt,
                updatedAt: Date()
            )
        } catch {
            if let error = error as? AIOAuthError {
                throw error
            }
            throw AIOAuthError.refreshFailed(error.localizedDescription)
        }
    }

    private func buildAuthorizeURL(redirectURI: String, state: String, codeChallenge: String) throws -> URL {
        var components = URLComponents(string: "\(issuer)/oauth/authorize")
        components?.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: "openid profile email offline_access"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "id_token_add_organizations", value: "true"),
            URLQueryItem(name: "codex_cli_simplified_flow", value: "true"),
            URLQueryItem(name: "originator", value: DeckChatGPTWireConstants.originatorValue),
            URLQueryItem(name: "state", value: state)
        ]
        guard let url = components?.url else {
            throw AIOAuthError.authorizationFailed("无法生成授权地址")
        }
        return url
    }

    private func exchangeAuthorizationCode(
        _ authorizationCode: String,
        redirectURI: String,
        codeVerifier: String
    ) async throws -> TokenExchangeResponse {
        guard let url = URL(string: "\(issuer)/oauth/token") else {
            throw AIOAuthError.authorizationFailed("无效的 token 接口地址")
        }

        let body = [
            "grant_type=\(Self.percentEncode("authorization_code"))",
            "code=\(Self.percentEncode(authorizationCode))",
            "redirect_uri=\(Self.percentEncode(redirectURI))",
            "client_id=\(Self.percentEncode(clientID))",
            "code_verifier=\(Self.percentEncode(codeVerifier))"
        ].joined(separator: "&")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AIOAuthError.authorizationFailed("服务器无响应")
            }
            guard (200..<300).contains(http.statusCode) else {
                throw AIOAuthError.authorizationFailed(AIProviderHTTP.stringBody(data))
            }

            let json = try AIProviderHTTP.decodeJSONDictionary(data)
            guard let accessToken = json["access_token"] as? String,
                  !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let refreshToken = json["refresh_token"] as? String,
                  !refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AIOAuthError.authorizationFailed("授权返回缺少 access_token 或 refresh_token")
            }

            let idToken = (json["id_token"] as? String).flatMap {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
            }
            let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? (json["expires_in"] as? Double)

            return TokenExchangeResponse(
                accessToken: accessToken,
                refreshToken: refreshToken,
                idToken: idToken,
                expiresIn: expiresIn
            )
        } catch {
            if let error = error as? AIOAuthError {
                throw error
            }
            throw AIOAuthError.authorizationFailed(error.localizedDescription)
        }
    }

    private func exchangeAPIKey(usingIDToken idToken: String?) async throws -> String {
        guard let idToken, !idToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIOAuthError.authorizationFailed("缺少 id_token，无法换取 API Key")
        }
        guard let url = URL(string: "\(issuer)/oauth/token") else {
            throw AIOAuthError.authorizationFailed("无效的 token 接口地址")
        }

        let body = [
            "grant_type=\(Self.percentEncode("urn:ietf:params:oauth:grant-type:token-exchange"))",
            "client_id=\(Self.percentEncode(clientID))",
            "requested_token=\(Self.percentEncode("openai-api-key"))",
            "subject_token=\(Self.percentEncode(idToken))",
            "subject_token_type=\(Self.percentEncode("urn:ietf:params:oauth:token-type:id_token"))"
        ].joined(separator: "&")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIOAuthError.authorizationFailed("API Key 交换失败：服务器无响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AIOAuthError.authorizationFailed("API Key 交换失败：\(AIProviderHTTP.stringBody(data))")
        }

        let json = try AIProviderHTTP.decodeJSONDictionary(data)
        guard let accessToken = json["access_token"] as? String,
              !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIOAuthError.authorizationFailed("API Key 交换失败：返回缺少 access_token")
        }
        return accessToken
    }

    private func beginLoginGate() throws {
        loginLock.lock()
        defer { loginLock.unlock() }
        if loginInProgress {
            throw AIOAuthError.loginInProgress
        }
        completedLoginResult = nil
        loginInProgress = true
    }

    private func endLoginGate() {
        loginLock.lock()
        loginInProgress = false
        loginLock.unlock()
    }

    private func finishBrowserLogin(result: Result<AIOAuthTokens, AIOAuthError>) {
        loginLock.lock()
        completedLoginResult = CompletedBrowserLoginResult(result)
        activeCallbackServer = nil
        activeLoginTask = nil
        loginInProgress = false
        loginLock.unlock()
    }

    private func clearActiveLoginState() {
        loginLock.lock()
        activeCallbackServer = nil
        activeLoginTask = nil
        loginInProgress = false
        loginLock.unlock()
    }

    private func currentLoginTask() -> Task<AIOAuthTokens, Error>? {
        loginLock.lock()
        defer { loginLock.unlock() }
        return activeLoginTask
    }

    private func takeCompletedLoginResult() -> CompletedBrowserLoginResult? {
        loginLock.lock()
        defer { loginLock.unlock() }
        let result = completedLoginResult
        completedLoginResult = nil
        return result
    }

    private func setActiveLoginTask(_ task: Task<AIOAuthTokens, Error>?) {
        loginLock.lock()
        activeLoginTask = task
        loginLock.unlock()
    }

    private func setActiveCallbackServer(_ callbackServer: OAuthCallbackServer?) {
        loginLock.lock()
        activeCallbackServer = callbackServer
        loginLock.unlock()
    }

    private static func currentAppLanguageCode() -> String {
        let candidates = Bundle.main.preferredLocalizations + Locale.preferredLanguages
        for candidate in candidates {
            if let normalized = normalizedSupportedLanguage(from: candidate) {
                return normalized
            }
        }
        return "en"
    }

    private static func normalizedSupportedLanguage(from raw: String) -> String? {
        let value = raw.lowercased()
        if value.hasPrefix("zh-hant") || value.hasPrefix("zh-tw") || value.hasPrefix("zh-hk") {
            return "zh-Hant"
        }
        if value.hasPrefix("zh") {
            return "zh-Hans"
        }
        if value.hasPrefix("en") {
            return "en"
        }
        if value.hasPrefix("de") {
            return "de"
        }
        if value.hasPrefix("fr") {
            return "fr"
        }
        if value.hasPrefix("ja") {
            return "ja"
        }
        if value.hasPrefix("ko") {
            return "ko"
        }
        return nil
    }

    private static func generatePKCEPair() -> PKCEPair {
        let verifier = randomURLSafeToken(byteCount: 64)
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = Data(digest).base64URLEncodedString()
        return PKCEPair(verifier: verifier, challenge: challenge)
    }

    private static func randomURLSafeToken(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        if status != errSecSuccess {
            let random = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            return Data(random.utf8).base64URLEncodedString()
        }
        return Data(bytes).base64URLEncodedString()
    }

    private static func jwtClaims(from jwt: String) -> JWTClaims? {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3 else { return nil }
        guard let payloadData = Data(base64URLEncoded: String(parts[1])),
              let object = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
            return nil
        }

        let directEmail = object["email"] as? String
        let profile = object["https://api.openai.com/profile"] as? [String: Any]
        let profileEmail = profile?["email"] as? String

        let auth = object["https://api.openai.com/auth"] as? [String: Any]
        let accountId = auth?["chatgpt_account_id"] as? String

        return JWTClaims(
            email: directEmail ?? profileEmail,
            accountId: accountId
        )
    }

    private static func jwtExpiry(from jwt: String) -> Date? {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3 else { return nil }
        guard let payloadData = Data(base64URLEncoded: String(parts[1])),
              let object = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
            return nil
        }
        if let exp = object["exp"] as? Double {
            return Date(timeIntervalSince1970: exp)
        }
        if let exp = object["exp"] as? Int {
            return Date(timeIntervalSince1970: Double(exp))
        }
        return nil
    }

    private static func percentEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)?
            .replacingOccurrences(of: "+", with: "%2B")
            .replacingOccurrences(of: "&", with: "%26")
            .replacingOccurrences(of: "=", with: "%3D") ?? value
    }

    private static let authEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, enc in
            var container = enc.singleValueContainer()
            try container.encode(AIOAuthService.encodeAuthDate(date))
        }
        return encoder
    }()

    private static let authDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let container = try dec.singleValueContainer()
            let value = try container.decode(String.self)
            if let date = AIOAuthService.decodeAuthDate(value) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date string: \(value)"
            )
        }
        return decoder
    }()

    private static let legacyDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private nonisolated static func makeISO8601Formatter(includeFractionalSeconds: Bool) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = includeFractionalSeconds
            ? [.withInternetDateTime, .withFractionalSeconds]
            : [.withInternetDateTime]
        return formatter
    }

    private nonisolated static func encodeAuthDate(_ date: Date) -> String {
        makeISO8601Formatter(includeFractionalSeconds: true).string(from: date)
    }

    private nonisolated static func decodeAuthDate(_ value: String) -> Date? {
        makeISO8601Formatter(includeFractionalSeconds: true).date(from: value)
            ?? makeISO8601Formatter(includeFractionalSeconds: false).date(from: value)
    }
}

private struct PKCEPair: Sendable {
    let verifier: String
    let challenge: String
}

private struct JWTClaims: Sendable {
    let email: String?
    let accountId: String?
}

private struct TokenExchangeResponse: Sendable {
    let accessToken: String
    let refreshToken: String
    let idToken: String?
    let expiresIn: Double?
}

private enum CompletedBrowserLoginResult {
    case success(AIOAuthTokens)
    case failure(AIOAuthError)

    init(_ result: Result<AIOAuthTokens, AIOAuthError>) {
        switch result {
        case .success(let tokens):
            self = .success(tokens)
        case .failure(let error):
            self = .failure(error)
        }
    }
}

private struct AuthDotJSON: Codable {
    var authMode: String?
    var openAIAPIKey: String?
    var tokens: AuthTokenSet?
    var lastRefresh: Date?

    enum CodingKeys: String, CodingKey {
        case authMode = "auth_mode"
        case openAIAPIKey = "OPENAI_API_KEY"
        case tokens
        case lastRefresh = "last_refresh"
    }
}

private struct AuthTokenSet: Codable {
    var idToken: String
    var accessToken: String
    var refreshToken: String
    var accountId: String?

    enum CodingKeys: String, CodingKey {
        case idToken = "id_token"
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case accountId = "account_id"
    }
}

private nonisolated final class OAuthCallbackServer: @unchecked Sendable {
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
                return .failed("登录超时，请重试。")
            }
            let first = await group.next() ?? .failed("登录流程中断")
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
                    continuationBox.value.resume(throwing: AIOAuthError.authorizationFailed("回调端口解析失败"))
                } else {
                    continuationBox.value.resume(returning: resolvedPort)
                }
            case .failed(let error):
                listenerBox.value.stateUpdateHandler = nil
                continuationBox.value.resume(throwing: error)
            case .cancelled:
                listenerBox.value.stateUpdateHandler = nil
                continuationBox.value.resume(throwing: AIOAuthError.authorizationFailed("本地回调服务已取消"))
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
                self.finish(.failed("本地回调接收失败"))
                return
            }

            var current = buffer
            if let data, !data.isEmpty {
                current.append(data)
            }

            if current.count > 64 * 1024 {
                self.sendResponse(on: connection, status: "413 Payload Too Large", body: "Too Large")
                self.finish(.failed("回调请求过大"))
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
            finish(.failed("回调请求格式无效"))
            return
        }

        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendResponse(on: connection, status: "400 Bad Request", body: "Bad Request")
            finish(.failed("回调请求格式无效"))
            return
        }

        let rawPath = String(parts[1])
        guard let url = URL(string: "http://localhost\(rawPath)"),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            sendResponse(on: connection, status: "400 Bad Request", body: "Bad Request")
            finish(.failed("回调参数解析失败"))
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
                finish(.failed("state 校验失败"))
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
                finish(.failed("授权码缺失"))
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
        let pageTitle = htmlEscaped(localized("Deck · 安全登录"))
        let openDeckButton = htmlEscaped(localized("打开 Deck"))
        let hint = htmlEscaped(localized("这个页面可以直接关闭。"))

        let icon: String
        let title: String
        let subtitle: String

        switch state {
        case .success:
            icon = "✓"
            title = localized("授权已完成")
            subtitle = localized("你已完成 ChatGPT 授权，可以返回 Deck 继续使用。")
        case .cancelled:
            icon = "×"
            title = localized("已取消授权")
            subtitle = localized("本次登录流程已取消，你可以返回 Deck 重新登录。")
        case .failed:
            icon = "!"
            title = localized("授权遇到问题")
            subtitle = localized("请关闭此页面并在 Deck 中重试。")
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

private extension Data {
    init?(base64URLEncoded base64URL: String) {
        var base64 = base64URL
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        self.init(base64Encoded: base64)
    }

    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

enum AIKeychainAccount: String {
    case openaiAPIKey = "openai_api_key"
    case anthropicAPIKey = "anthropic_api_key"
    case openRouterAPIKey = "openrouter_api_key"
    case localAPIKey = "local_api_key"
}

final class AIKeychainService {
    static let shared = AIKeychainService()

    private let serviceName = "com.deck.ai"

    private init() {}

    func getAPIKey(for provider: AIProviderType) -> String? {
        guard let account = accountName(for: provider) else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    func setAPIKey(_ key: String, for provider: AIProviderType) -> Bool {
        guard let account = accountName(for: provider) else { return false }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.isEmpty {
            return deleteAPIKey(for: provider)
        }

        let data = Data(trimmed.utf8)

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            rememberHint(of: trimmed, for: provider)
            return true
        }
        if updateStatus != errSecItemNotFound {
            AppLogger.shared.error("AIKeychainService: 更新 keychain 失败 status=\(updateStatus)")
            return false
        }

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus != errSecSuccess {
            AppLogger.shared.error("AIKeychainService: 写入 keychain 失败 status=\(addStatus)")
            return false
        }
        rememberHint(of: trimmed, for: provider)
        return true
    }

    /// Whether a key is saved, from the hint kept beside it; never reads the Keychain.
    func hasAPIKey(for provider: AIProviderType) -> Bool {
        DeckUserDefaults.aiAPIKeyHints[provider.rawValue] != nil
    }

    /// The last characters of the saved key, for settings to show.
    func apiKeyHint(for provider: AIProviderType) -> String? {
        DeckUserDefaults.aiAPIKeyHints[provider.rawValue]
    }

    private func rememberHint(of key: String, for provider: AIProviderType) {
        var hints = DeckUserDefaults.aiAPIKeyHints
        hints[provider.rawValue] = String(key.suffix(4))
        DeckUserDefaults.aiAPIKeyHints = hints
    }

    @discardableResult
    func deleteAPIKey(for provider: AIProviderType) -> Bool {
        guard let account = accountName(for: provider) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            AppLogger.shared.error("AIKeychainService: 删除 keychain 失败 status=\(status)")
            return false
        }
        var hints = DeckUserDefaults.aiAPIKeyHints
        hints[provider.rawValue] = nil
        DeckUserDefaults.aiAPIKeyHints = hints
        return true
    }

    private func accountName(for provider: AIProviderType) -> String? {
        switch provider {
        case .openaiAPI:
            return AIKeychainAccount.openaiAPIKey.rawValue
        case .anthropic:
            return AIKeychainAccount.anthropicAPIKey.rawValue
        case .openRouter:
            return AIKeychainAccount.openRouterAPIKey.rawValue
        case .ollama:
            return AIKeychainAccount.localAPIKey.rawValue
        case .chatgpt, .claude, .cursor, .gemini:
            return nil
        }
    }
}
