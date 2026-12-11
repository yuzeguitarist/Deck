// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// ChatGPT OAuth token persistence + OAuth login helper

import AppKit
import CryptoKit
import Darwin
import Foundation
import Security

final class AIOAuthService {
    static let shared = AIOAuthService()

    private let issuer = "https://auth.openai.com"
    private let preferredCallbackPort: UInt16 = 1455
    private let clientID: String
    private let keychainService = "com.deck.ai"
    private let keychainAccount = "chatgpt_oauth_tokens"

    private let fileManager = FileManager.default
    private let session: URLSession
    private let tokenFileURL: URL
    private let lock = NSLock()
    /// Monotonically incremented on every logout so in-flight token refreshes or logins cannot resurrect credentials (AI-06).
    private var authEpoch: UInt64 = 0
    private var refreshing: Task<String, Error>?
    private let loginLock = NSLock()
    private var loginInProgress = false
    private var activeCallbackServer: OAuthCallbackServer?
    private var activeLoginTask: Task<AIOAuthTokens, Error>?
    private var completedLoginResult: CompletedBrowserLoginResult?

    private init(session: URLSession = AIHTTPRedirectDelegate.sharedSession) {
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

        if let keychainData = readKeychainDataLocked(),
           let decoded = decodeTokens(from: keychainData) {
            // Retry removing any leftover legacy 1.4.7 plaintext auth.json once Keychain holds the tokens (AI-07).
            if fileManager.fileExists(atPath: tokenFileURL.path) {
                try? fileManager.removeItem(at: tokenFileURL)
            }
            return decoded
        }

        // Seamless 1.4.7 -> 1.4.8 upgrade & fallback: load legacy auth.json, migrate into Keychain,
        // preserving any legacy derived OPENAI_API_KEY solely so logout can clean it up without
        // touching user-entered OpenAI keys, and remove plaintext auth.json once Keychain succeeds (AI-07).
        guard fileManager.fileExists(atPath: tokenFileURL.path),
              let fileData = try? Data(contentsOf: tokenFileURL),
              let decoded = decodeTokens(from: fileData) else {
            return nil
        }

        let legacyDerivedKey = extractLegacyDerivedAPIKey(from: fileData)
        if let migratedData = encodeTokensPayload(decoded, legacyDerivedAPIKey: legacyDerivedKey),
           writeKeychainDataLocked(migratedData) {
            try? fileManager.removeItem(at: tokenFileURL)
        }
        return decoded
    }

    @discardableResult
    func saveTokens(_ tokens: AIOAuthTokens) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return saveTokensLocked(tokens)
    }

    private func saveTokensIfEpochMatches(_ tokens: AIOAuthTokens, expectedEpoch: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard authEpoch == expectedEpoch else { return false }
        return saveTokensLocked(tokens)
    }

    private func saveTokensLocked(_ tokens: AIOAuthTokens) -> Bool {
        // Preserve any legacy 1.4.7 derived key record across refreshes until logout cleans it up;
        // new 1.4.8+ logins never create or write an OpenAI API key.
        let existingLegacyKey = readExistingLegacyDerivedAPIKeyLocked()
        guard let data = encodeTokensPayload(tokens, legacyDerivedAPIKey: existingLegacyKey) else {
            AppLogger.shared.error("AIOAuthService: encoding OAuth tokens failed")
            return false
        }

        // Prefer macOS Keychain (matching Codex keyring security). If Keychain is unavailable,
        // remove any stale Keychain item before falling back to an atomic 0600 file so an older
        // Keychain entry can never shadow the newly written fallback file (AI-05/AI-07).
        if writeKeychainDataLocked(data) {
            if fileManager.fileExists(atPath: tokenFileURL.path) {
                try? fileManager.removeItem(at: tokenFileURL)
            }
            return true
        }

        guard deleteKeychainDataLocked(), readKeychainDataLocked() == nil else {
            AppLogger.shared.error("AIOAuthService: refusing fallback write because a stale Keychain token record could not be removed")
            return false
        }
        return writeSecureFallbackFileLocked(data)
    }

    private func extractLegacyDerivedAPIKey(from data: Data) -> String? {
        guard let auth = try? Self.authDecoder.decode(AuthDotJSON.self, from: data),
              auth.authMode == "chatgpt",
              let key = auth.openAIAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            return nil
        }
        return key
    }

    private func readExistingLegacyDerivedAPIKeyLocked() -> String? {
        if let keychainData = readKeychainDataLocked(),
           let key = extractLegacyDerivedAPIKey(from: keychainData) {
            return key
        }
        if let fileData = try? Data(contentsOf: tokenFileURL),
           let key = extractLegacyDerivedAPIKey(from: fileData) {
            return key
        }
        return nil
    }

    @discardableResult
    func clearTokens() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let keychainCleared = deleteKeychainDataLocked()
        var fileCleared = true
        if fileManager.fileExists(atPath: tokenFileURL.path) {
            do {
                try fileManager.removeItem(at: tokenFileURL)
            } catch {
                fileCleared = false
                AppLogger.shared.error("AIOAuthService: failed removing fallback token file: \(error.localizedDescription)")
            }
        }
        return keychainCleared && fileCleared
    }

    private func decodeTokens(from data: Data) -> AIOAuthTokens? {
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

    private func encodeTokensPayload(_ tokens: AIOAuthTokens, legacyDerivedAPIKey: String? = nil) -> Data? {
        let auth = AuthDotJSON(
            authMode: "chatgpt",
            openAIAPIKey: legacyDerivedAPIKey,
            tokens: AuthTokenSet(
                idToken: tokens.idToken ?? "",
                accessToken: tokens.accessToken,
                refreshToken: tokens.refreshToken,
                accountId: tokens.accountId
            ),
            lastRefresh: tokens.updatedAt
        )
        return try? Self.authEncoder.encode(auth)
    }

    private func readKeychainDataLocked() -> Data? {
        #if DEBUG
        if MemOptIsolation.isActive {
            return IsolatedKeychain[keychainAccount]
        }
        #endif
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return data
    }

    private func writeKeychainDataLocked(_ data: Data) -> Bool {
        #if DEBUG
        if MemOptIsolation.isActive {
            IsolatedKeychain[keychainAccount] = data
            return true
        }
        #endif
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        let updateAttributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus != errSecItemNotFound {
            AppLogger.shared.error("AIOAuthService: keychain update failed status=\(updateStatus)")
            return false
        }

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return true
        }
        if addStatus == errSecDuplicateItem {
            return SecItemUpdate(baseQuery as CFDictionary, updateAttributes as CFDictionary) == errSecSuccess
        }
        AppLogger.shared.error("AIOAuthService: keychain add failed status=\(addStatus)")
        return false
    }

    @discardableResult
    private func deleteKeychainDataLocked() -> Bool {
        #if DEBUG
        if MemOptIsolation.isActive {
            IsolatedKeychain[keychainAccount] = nil
            return true
        }
        #endif
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound {
            return true
        }
        AppLogger.shared.error("AIOAuthService: keychain delete failed status=\(status)")
        return false
    }

    private func writeSecureFallbackFileLocked(_ data: Data) -> Bool {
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

            let tempURL = parent.appendingPathComponent(".auth.json.\(UUID().uuidString).tmp")
            let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
            guard fd >= 0 else {
                AppLogger.shared.error("AIOAuthService: failed to create secure fallback token file")
                return false
            }
            let wroteAll: Bool = data.withUnsafeBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else { return true }
                var written = 0
                while written < rawBuffer.count {
                    let count = Darwin.write(fd, baseAddress.advanced(by: written), rawBuffer.count - written)
                    if count <= 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    written += count
                }
                return true
            }
            let synced = wroteAll && Darwin.fsync(fd) == 0
            let closed = Darwin.close(fd) == 0
            guard synced && closed else {
                try? fileManager.removeItem(at: tempURL)
                AppLogger.shared.error("AIOAuthService: failed writing secure fallback token file")
                return false
            }
            guard Darwin.rename(tempURL.path, tokenFileURL.path) == 0 else {
                try? fileManager.removeItem(at: tempURL)
                AppLogger.shared.error("AIOAuthService: failed renaming secure fallback token file")
                return false
            }
            return true
        } catch {
            AppLogger.shared.error("AIOAuthService: saving fallback token file failed: \(error.localizedDescription)")
            return false
        }
    }

    func validAccessToken() async throws -> String {
        guard let tokens = loadTokens() else {
            throw AIOAuthError.notLoggedIn
        }
        if !tokens.isAccessTokenExpired {
            return tokens.accessToken
        }
        return try await forceRefreshAccessToken()
    }

    /// Concurrent callers share one refresh, because a refresh token can be used only once.
    @discardableResult
    func forceRefreshAccessToken() async throws -> String {
        let task = lock.withLock {
            if let refreshing { return refreshing }
            let epoch = authEpoch
            let task = Task {
                defer {
                    lock.withLock {
                        if authEpoch == epoch {
                            refreshing = nil
                        }
                    }
                }
                try Task.checkCancellation()
                guard let tokens = loadTokens() else { throw AIOAuthError.notLoggedIn }
                let refreshed = try await refreshTokens(tokens, forceRefresh: true)
                try Task.checkCancellation()
                guard saveTokensIfEpochMatches(refreshed, expectedEpoch: epoch) else {
                    let stillCurrent = lock.withLock { authEpoch == epoch }
                    throw stillCurrent
                        ? AIOAuthError.refreshFailed("the new tokens cannot be saved")
                        : AIOAuthError.notLoggedIn
                }
                return refreshed.accessToken
            }
            refreshing = task
            return task
        }
        return try await task.value
    }

    func currentAccountId() -> String? {
        loadTokens()?.accountId
    }

    @discardableResult
    func logout() -> Bool {
        let (inFlightRefresh, legacyDerivedKey, keychainCleared, fileCleared): (Task<String, Error>?, String?, Bool, Bool) = lock.withLock {
            authEpoch &+= 1
            let active = refreshing
            refreshing = nil
            let legacyKey = readExistingLegacyDerivedAPIKeyLocked()
            let deletedKeychain = deleteKeychainDataLocked() && readKeychainDataLocked() == nil
            var deletedFile = true
            if fileManager.fileExists(atPath: tokenFileURL.path) {
                do {
                    try fileManager.removeItem(at: tokenFileURL)
                } catch {
                    deletedFile = false
                    AppLogger.shared.error("AIOAuthService: logout failed removing fallback token file: \(error.localizedDescription)")
                }
            }
            return (active, legacyKey, deletedKeychain, deletedFile)
        }
        inFlightRefresh?.cancel()
        cancelCurrentLogin()
        if let legacyDerivedKey,
           AIKeychainService.shared.getAPIKey(for: .openaiAPI)?.trimmingCharacters(in: .whitespacesAndNewlines) == legacyDerivedKey {
            AIKeychainService.shared.deleteAPIKey(for: .openaiAPI)
        }
        return keychainCleared && fileCleared
    }

    func cancelCurrentLogin() {
        loginLock.lock()
        let callbackServer = activeCallbackServer
        let loginTask = activeLoginTask
        loginLock.unlock()
        loginTask?.cancel()
        callbackServer?.cancelFromDeck()
    }

    func startBrowserLoginSession(
        openBrowser: Bool = true,
        allowManualBrowserFallback: Bool = false
    ) async throws -> AIOAuthBrowserLoginStart {
        try beginLoginGate()
        let loginEpoch = lock.withLock { authEpoch }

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
                throw AIOAuthError.authorizationFailed("no port for the callback")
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
                    try Task.checkCancellation()
                    let callback = try await callbackServer.waitForCallback(timeout: 300)
                    try Task.checkCancellation()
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
                    try Task.checkCancellation()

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

                    guard service.saveTokensIfEpochMatches(normalized, expectedEpoch: loginEpoch) else {
                        let stillCurrent = service.lock.withLock { service.authEpoch == loginEpoch }
                        throw stillCurrent ? AIOAuthError.invalidTokenFile : AIOAuthError.loginCancelled
                    }

                    finalResult = .success(normalized)
                } catch is CancellationError {
                    finalResult = .failure(.loginCancelled)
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

        throw AIOAuthError.authorizationFailed("no sign-in is in progress")
    }

    private func refreshTokens(_ tokens: AIOAuthTokens, forceRefresh: Bool) async throws -> AIOAuthTokens {
        guard !tokens.refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIOAuthError.notLoggedIn
        }

        if !forceRefresh && !tokens.isAccessTokenExpired {
            return tokens
        }

        guard let url = URL(string: "\(issuer)/oauth/token") else {
            throw AIOAuthError.refreshFailed("invalid refresh address")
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
                throw AIOAuthError.refreshFailed("no response")
            }
            guard (200..<300).contains(http.statusCode) else {
                throw AIOAuthError.refreshFailed(AIProviderHTTP.stringBody(data))
            }

            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw AIOAuthError.invalidTokenFile
            }

            guard let accessToken = json["access_token"] as? String, !accessToken.isEmpty else {
                throw AIOAuthError.refreshFailed("no access_token in the response")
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
            throw AIOAuthError.authorizationFailed("no authorization address")
        }
        return url
    }

    private func exchangeAuthorizationCode(
        _ authorizationCode: String,
        redirectURI: String,
        codeVerifier: String
    ) async throws -> TokenExchangeResponse {
        guard let url = URL(string: "\(issuer)/oauth/token") else {
            throw AIOAuthError.authorizationFailed("invalid token address")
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
                throw AIOAuthError.authorizationFailed("no response")
            }
            guard (200..<300).contains(http.statusCode) else {
                throw AIOAuthError.authorizationFailed(AIProviderHTTP.stringBody(data))
            }

            let json = try AIProviderHTTP.decodeJSONDictionary(data)
            guard let accessToken = json["access_token"] as? String,
                  !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let refreshToken = json["refresh_token"] as? String,
                  !refreshToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AIOAuthError.authorizationFailed("no access_token or refresh_token in the response")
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
        if case .failure(.authorizationFailed(let reason)) = result { AppLogger.shared.error("AIOAuthService: \(reason.prefix(200))") }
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
