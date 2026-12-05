// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// The AI accounts added in settings: who is signed in to each, and the models each one offers,
// read from the provider itself (its command-line tool or its models endpoint).

import AppKit
import Combine
import Foundation
import LocalAuthentication
import Security

@MainActor
final class AIAccountStore: ObservableObject {
    static let shared = AIAccountStore()

    enum Status: Equatable {
        case checking
        case ready
        case signedOut
        /// The provider's command-line tool is not installed.
        case missingTool
        /// A local server or API that did not answer.
        case unreachable
        case failed(String)
    }

    struct Account: Equatable {
        var status: Status = .checking
        var email: String?
        var plan: String?
        /// A short line about the account: a key's last characters, a server address.
        var detail: String?
    }

    /// The providers the user added, in the order they were added.
    @Published private(set) var providers: [AIProviderType]
    @Published private(set) var accounts: [AIProviderType: Account] = [:]
    @Published private(set) var models: [AIProviderType: [AIModelInfo]] = [:]
    @Published private(set) var refreshingModels: Set<AIProviderType> = []
    /// How much of each plan is used, as last read from it.
    @Published private(set) var usage: [AIProviderType: AIPlanUsage] = [:]
    /// The provider whose sign-in is waiting for the person.
    @Published private(set) var signingIn: AIProviderType?

    private var signInTask: Task<Void, Never>?
    private var refreshTasks: [AIProviderType: Task<Void, Never>] = [:]
    private var usageTasks: [AIProviderType: Task<Void, Never>] = [:]
    private static let modelListLifetime: TimeInterval = 6 * 60 * 60
    private static let usageLifetime: TimeInterval = 5 * 60
    private static let migrationKey = "aiAccountsMigrated"

    private init() {
        providers = DeckUserDefaults.aiConnectedProviders.compactMap(AIProviderType.init(rawValue:))
        if !UserDefaults.standard.bool(forKey: Self.migrationKey) {
            providers = Self.providersConfiguredBefore()
            DeckUserDefaults.aiConnectedProviders = providers.map(\.rawValue)
            UserDefaults.standard.set(true, forKey: Self.migrationKey)
        }
        for provider in AIProviderType.allCases {
            let cached = AIModelCatalogCache.models(for: provider)
            if !cached.isEmpty { models[provider] = cached }
        }
    }

    /// Accounts that existed before accounts were listed in settings: the selected provider,
    /// a ChatGPT sign-in, and saved API keys (looked up without reading them).
    private static func providersConfiguredBefore() -> [AIProviderType] {
        var found: [AIProviderType] = []
        if AIOAuthService.shared.isLoggedIn() { found.append(.chatgpt) }
        for provider in [AIProviderType.anthropic, .openaiAPI, .ollama] where keyExists(for: provider) {
            found.append(provider)
        }
        if let selected = AIProviderType(rawValue: DeckUserDefaults.aiProviderType),
           !found.contains(selected),
           selected == .ollama ? !DeckUserDefaults.aiOllamaModel.isEmpty : selected == .chatgpt {
            found.append(selected)
        }
        return found
    }

    /// Whether a key is in the Keychain, asked without reading it and without a prompt.
    private static func keyExists(for provider: AIProviderType) -> Bool {
        let accounts: [AIProviderType: String] = [
            .openaiAPI: AIKeychainAccount.openaiAPIKey.rawValue,
            .anthropic: AIKeychainAccount.anthropicAPIKey.rawValue,
            .ollama: AIKeychainAccount.localAPIKey.rawValue
        ]
        guard let account = accounts[provider] else { return false }
        let context = LAContext()
        context.interactionNotAllowed = true
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.deck.ai",
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnAttributes as String: true,
            kSecUseAuthenticationContext as String: context
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    // MARK: - State

    func account(_ provider: AIProviderType) -> Account {
        accounts[provider] ?? Account()
    }

    func isUsable(_ provider: AIProviderType) -> Bool {
        guard providers.contains(provider) else { return false }
        switch accounts[provider]?.status {
        case .missingTool, .signedOut:
            return false
        default:
            return true
        }
    }

    /// The models a provider offers, as last read from it. Claude Code takes model aliases,
    /// so its list is known before the tool has answered.
    func models(for provider: AIProviderType) -> [AIModelInfo] {
        if let listed = models[provider], !listed.isEmpty { return listed }
        return provider == .claude ? AIModelCatalog.claudeCode : []
    }

    // MARK: - Adding and removing

    /// Adds a provider. The first one added becomes the model for chats.
    func add(_ provider: AIProviderType) {
        if !providers.contains(provider) {
            providers.append(provider)
            DeckUserDefaults.aiConnectedProviders = providers.map(\.rawValue)
            if providers.count == 1 || !providers.contains(where: { $0.rawValue == DeckUserDefaults.aiProviderType }) {
                DeckUserDefaults.aiProviderType = provider.rawValue
            }
        }
        refresh(provider, forceModels: true)
    }

    /// Removes a provider from Deck. Command-line tools stay signed in: their sign-in is not Deck's.
    func remove(_ provider: AIProviderType) {
        if signingIn == provider { cancelSignIn() }
        refreshTasks[provider]?.cancel()
        providers.removeAll { $0 == provider }
        DeckUserDefaults.aiConnectedProviders = providers.map(\.rawValue)
        accounts[provider] = nil
        models[provider] = nil
        usageTasks[provider]?.cancel()
        usageTasks[provider] = nil
        usage[provider] = nil
        AIModelCatalogCache.remove(provider)
        switch provider {
        case .chatgpt:
            AIOAuthService.shared.logout()
        case .anthropic, .openaiAPI, .openRouter, .ollama:
            AIKeychainService.shared.deleteAPIKey(for: provider)
        case .claude, .cursor, .gemini:
            break
        }
        if DeckUserDefaults.aiProviderType == provider.rawValue {
            DeckUserDefaults.aiProviderType = providers.first?.rawValue ?? AIProviderType.openaiAPI.rawValue
        }
        if DeckUserDefaults.aiRulesProviderType == provider.rawValue {
            DeckUserDefaults.aiRulesProviderType = ""
        }
    }

    /// Saves an API key (and the server it belongs to) and adds the provider.
    @discardableResult
    func saveKey(_ key: String, baseURL: String?, for provider: AIProviderType) -> Bool {
        var configuration = AIProviderConfiguration.fromUserDefaults()
        if let baseURL = baseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !baseURL.isEmpty {
            switch provider {
            case .openaiAPI: configuration.openAIBaseURL = baseURL
            case .anthropic: configuration.anthropicBaseURL = baseURL
            case .ollama: configuration.ollamaBaseURL = baseURL
            default: break
            }
            configuration.persistToUserDefaults()
        }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider == .ollama && trimmed.isEmpty {
            AIKeychainService.shared.deleteAPIKey(for: .ollama)
        } else if !AIKeychainService.shared.setAPIKey(trimmed, for: provider) {
            return false
        }
        add(provider)
        return true
    }

    // MARK: - Signing in

    /// Starts the provider's own sign-in. Command-line tools sign in in Terminal; ChatGPT in the browser.
    func signIn(_ provider: AIProviderType) {
        cancelSignIn()
        signingIn = provider
        signInTask = Task { [weak self] in
            guard let self else { return }
            defer { if self.signingIn == provider { self.signingIn = nil } }
            switch provider {
            case .chatgpt:
                do {
                    _ = try await AIOAuthService.shared.startBrowserLogin(openBrowser: true)
                    self.add(.chatgpt)
                } catch {
                    if !(error is CancellationError) {
                        self.update(provider) { $0.status = .failed(error.localizedDescription) }
                    }
                }
            case .claude, .cursor, .gemini:
                await self.signInWithCommandLine(provider)
            default:
                break
            }
        }
    }

    func cancelSignIn() {
        if signingIn == .chatgpt { AIOAuthService.shared.cancelCurrentLogin() }
        signInTask?.cancel()
        signInTask = nil
        signingIn = nil
    }

    private func signInWithCommandLine(_ provider: AIProviderType) async {
        guard let tool = AgentCLITool(provider: provider) else { return }
        guard let executable = await AgentCLI.locate(tool, refresh: true) else {
            update(provider) { $0.status = .missingTool }
            if !providers.contains(provider) {
                providers.append(provider)
                DeckUserDefaults.aiConnectedProviders = providers.map(\.rawValue)
            }
            return
        }
        // Already signed in: nothing to do in Terminal.
        if await identity(of: provider)?.signedIn == true {
            add(provider)
            return
        }
        do {
            try AgentCLI.openInTerminal(executable, tool.signInArguments)
        } catch {
            update(provider) { $0.status = .failed(error.localizedDescription) }
            return
        }
        // Wait for the sign-in to finish in Terminal, up to ten minutes.
        for _ in 0..<300 {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            if await identity(of: provider)?.signedIn == true {
                add(provider)
                return
            }
        }
    }

    // MARK: - Refreshing

    func refreshAll(forceModels: Bool = false) {
        for provider in providers {
            refresh(provider, forceModels: forceModels)
        }
    }

    func refresh(_ provider: AIProviderType, forceModels: Bool = false) {
        refreshTasks[provider]?.cancel()
        if accounts[provider] == nil { accounts[provider] = Account() }
        refreshTasks[provider] = Task { [weak self] in
            guard let self else { return }
            let identity = await self.identity(of: provider)
            guard !Task.isCancelled else { return }
            if let identity {
                self.update(provider) { account in
                    account.status = identity.status
                    account.email = identity.email ?? account.email
                    account.plan = identity.plan ?? account.plan
                    account.detail = identity.detail
                }
            }
            if self.account(provider).status == .ready {
                self.refreshUsage(provider, force: forceModels)
            }
            let stale = AIModelCatalogCache.updatedAt(for: provider).map { -$0.timeIntervalSinceNow > Self.modelListLifetime } ?? true
            guard forceModels || stale || (self.models[provider] ?? []).isEmpty,
                  self.account(provider).status == .ready else { return }
            await self.refreshModels(provider)
        }
    }

    /// Usage an agent reported while answering. It names no plan, so the plan already known stays.
    func record(_ reported: AIPlanUsage, for provider: AIProviderType) {
        if let known = usage[provider], known.readAt > reported.readAt { return }
        var reading = reported
        reading.plan = reading.plan ?? usage[provider]?.plan
        usage[provider] = reading
    }

    /// Reads how much of the plan is used, unless it was read in the last few minutes.
    func refreshUsage(_ provider: AIProviderType, force: Bool = false) {
        guard AIUsageFetcher.reads(provider), usageTasks[provider] == nil else { return }
        if !force, let known = usage[provider], -known.readAt.timeIntervalSinceNow < Self.usageLifetime { return }
        usageTasks[provider] = Task { [weak self] in
            let read = await AIUsageFetcher.read(provider)
            guard let self, !Task.isCancelled else { return }
            self.usageTasks[provider] = nil
            if let read { self.usage[provider] = read }
        }
    }

    private func refreshModels(_ provider: AIProviderType) async {
        refreshingModels.insert(provider)
        defer { refreshingModels.remove(provider) }
        guard let list = try? await AIModelLister.models(for: provider), !list.isEmpty else { return }
        guard !Task.isCancelled else { return }
        models[provider] = list
        AIModelCatalogCache.store(list, for: provider)
        if provider == .gemini, account(provider).status != .ready {
            update(provider) { $0.status = .ready }
        }
    }

    private struct Identity {
        var signedIn: Bool
        var status: Status
        var email: String?
        var plan: String?
        var detail: String?
    }

    private func identity(of provider: AIProviderType) async -> Identity? {
        switch provider {
        case .claude:
            guard let executable = await AgentCLI.locate(.claudeCode) else {
                return Identity(signedIn: false, status: .missingTool)
            }
            if let output = await AgentCLI.run(executable, ["auth", "status"], timeout: 15),
               let identity = AIModelCatalog.claudeAuthStatus(output.stdout) {
                let remembered = Self.claudeRememberedAccount()
                return Identity(
                    signedIn: identity.signedIn,
                    status: identity.signedIn ? .ready : .signedOut,
                    email: identity.email ?? remembered?.email,
                    plan: identity.plan ?? remembered?.plan
                )
            }
            let remembered = Self.claudeRememberedAccount()
            return Identity(signedIn: remembered?.signedIn ?? false, status: remembered?.signedIn == true ? .ready : .signedOut, email: remembered?.email, plan: remembered?.plan)
        case .cursor:
            guard let executable = await AgentCLI.locate(.cursor) else {
                return Identity(signedIn: false, status: .missingTool)
            }
            guard let output = await AgentCLI.run(executable, ["status", "--format", "json"], timeout: 20),
                  let identity = AIModelCatalog.cursorStatus(output.stdout) else {
                return Identity(signedIn: false, status: .signedOut)
            }
            return Identity(signedIn: identity.signedIn, status: identity.signedIn ? .ready : .signedOut, email: identity.email)
        case .gemini:
            guard let executable = await AgentCLI.locate(.antigravity) else {
                return Identity(signedIn: false, status: .missingTool)
            }
            guard let output = await AgentCLI.run(executable, ["models"], timeout: 45) else {
                return Identity(signedIn: false, status: .signedOut, detail: AgentCLITool.antigravity.displayName)
            }
            let listed = AIModelCatalog.antigravityModels(output.text)
            if !listed.isEmpty {
                models[.gemini] = listed
                AIModelCatalogCache.store(listed, for: .gemini)
            }
            return Identity(
                signedIn: !listed.isEmpty,
                status: listed.isEmpty ? .signedOut : .ready,
                detail: AgentCLITool.antigravity.displayName
            )
        case .chatgpt:
            guard AIOAuthService.shared.isLoggedIn() else {
                return Identity(signedIn: false, status: .signedOut)
            }
            let tokens = AIOAuthService.shared.loadTokens()
            let claims = AIModelCatalog.chatGPTIdentity(idToken: tokens?.idToken)
            return Identity(
                signedIn: true,
                status: .ready,
                email: claims.email ?? tokens?.userEmail,
                plan: claims.plan
            )
        case .anthropic, .openaiAPI, .openRouter:
            guard let hint = AIKeychainService.shared.apiKeyHint(for: provider) else {
                return Identity(signedIn: false, status: .signedOut)
            }
            return Identity(signedIn: true, status: .ready, detail: Self.keyDetail(hint: hint, provider: provider))
        case .ollama:
            let configuration = AIProviderConfiguration.fromUserDefaults()
            let host = URL(string: configuration.ollamaBaseURL)?.host(percentEncoded: false) ?? configuration.ollamaBaseURL
            let reachable = (try? await AIModelLister.models(for: .ollama)) != nil
            return Identity(
                signedIn: reachable,
                status: reachable ? .ready : .unreachable,
                detail: configuration.localAIClient.title + " · " + host
            )
        }
    }

    private static func keyDetail(hint: String, provider: AIProviderType) -> String {
        let key = hint.isEmpty ? NSLocalizedString("已保存", comment: "AI settings: key saved") : "••••" + hint
        guard provider == .openaiAPI else { return key }
        let base = AIProviderConfiguration.fromUserDefaults().openAIBaseURL
        guard !AIProviderConfiguration.isOfficialOpenAIBaseURL(base),
              let host = URL(string: base)?.host(percentEncoded: false) else { return key }
        return key + " · " + host
    }

    private static func claudeRememberedAccount() -> AIAccountIdentity? {
        let file = URL(fileURLWithPath: AgentCLI.userHome).appendingPathComponent(".claude.json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        return AIModelCatalog.claudeConfigAccount(data)
    }

    private func update(_ provider: AIProviderType, _ change: (inout Account) -> Void) {
        var account = accounts[provider] ?? Account()
        change(&account)
        accounts[provider] = account
    }
}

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
            return native ? AIModelCatalog.ollamaModels(data) : AIModelCatalog.openAICompatibleModels(data, chatOnly: false)
        }
    }

    private static func fetch(_ request: URLRequest) async throws -> Data {
        var request = request
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIProviderError.invalidResponse("无效的 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AIProviderError.httpStatus(http.statusCode, AIProviderHTTP.stringBody(data))
        }
        return data
    }
}

/// Reads how much of a plan is used from the provider, without running a model.
enum AIUsageFetcher {
    static func reads(_ provider: AIProviderType) -> Bool {
        provider == .claude || provider == .chatgpt || provider == .gemini
    }

    static func read(_ provider: AIProviderType) async -> AIPlanUsage? {
        switch provider {
        case .claude:
            guard let executable = await AgentCLI.locate(.claudeCode) else { return nil }
            let request = #"{"type":"control_request","request_id":"deck-usage","request":{"subtype":"get_usage","skip_behaviors":true}}"#
            let arguments = [
                "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--safe-mode",
                "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#, "--tools", "", "--no-session-persistence"
            ]
            guard let line = await AgentCLI.converse(
                executable,
                arguments,
                input: Data((request + "\n").utf8),
                timeout: 20,
                isAnswer: { AIPlanUsageReader.isControlResponse($0) }
            ) else { return nil }
            return AIPlanUsageReader.claude(line, readAt: Date())
        case .chatgpt:
            return try? await ChatGPTProvider.subscriptionUsage()
        case .gemini:
            guard let executable = await AgentCLI.locate(.antigravity),
                  let output = await AgentCLI.run(executable, ["-p", "/usage", "--output-format", "json"], timeout: 45) else { return nil }
            return AIPlanUsageReader.antigravity(output.text, readAt: Date())
        case .cursor, .anthropic, .openaiAPI, .openRouter, .ollama:
            return nil
        }
    }
}
