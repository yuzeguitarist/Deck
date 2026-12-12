// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// The AI accounts and the chosen model, as settings has them. deckclip keeps none of this itself:
// it shows what Deck says, changes it through AIAccountStore like settings does, and is told when it
// changes elsewhere.

import Combine
import Foundation

extension DeckClipCommands {
    static let accounts: [String: Command] = [
        "ai.state": { _ in
            try await requireHistoryAccess()
            AIAccountStore.shared.refreshAll()
            return state()
        },
        "ai.watch": watch,
        "ai.select": { request in
            try await requireHistoryAccess()
            AIAccountStore.shared.select(try choice(request) ?? AIAccountStore.shared.selection)
            return state()
        },
        "ai.permissions": { request in
            let mode = try request.requiredString("mode")
            guard let permissions = AIPermissionMode(rawValue: mode) else { throw DeckClipRefusal.badRequest("mode must be ask, auto or full") }
            // Elevating AI permissions (especially to full autonomy) requires authentication in Security Mode (CLI-16).
            try await requireHistoryAccess(allowCached: permissions != .full)
            DeckUserDefaults.aiPermissionMode = permissions
            return state()
        },
        "ai.refresh": { _ in
            try await requireHistoryAccess()
            AIAccountStore.shared.refreshAll(forceModels: true)
            return state()
        },
        "ai.remove": { request in
            try await requireHistoryAccess()
            AIAccountStore.shared.remove(try provider(request))
            return state()
        },
        "ai.sign_in": signIn,
        "ai.save_key": saveKey
    ]

    // MARK: - What deckclip shows

    static func state() -> [String: Any] {
        let store = AIAccountStore.shared
        let selection = store.selection
        return [
            "accounts": AIProviderType.allCases.map(account),
            "selection": describe(selection),
            "permissions": DeckUserDefaults.aiPermissionMode.rawValue
        ]
    }

    static func describe(_ choice: AIModelChoice) -> [String: Any] {
        let model = AIAccountStore.shared.models(for: choice.provider).first { $0.id == choice.model }
        return [
            "provider": choice.provider.rawValue,
            "provider_name": choice.provider.settingsTitle,
            "model": choice.model,
            "model_name": model?.name ?? choice.model,
            "effort": choice.effort,
            "effort_name": choice.effort.isEmpty ? "" : AIModelEfforts.title(choice.effort),
            "usable": AIAccountStore.shared.isUsable(choice.provider)
        ]
    }

    private static func account(_ provider: AIProviderType) -> [String: Any] {
        let store = AIAccountStore.shared
        let configuration = AIProviderConfiguration.fromUserDefaults()
        let isConnected = store.providers.contains(provider)
        var fields: [String: Any] = [
            "id": provider.rawValue,
            "name": provider.settingsTitle,
            "kind": provider == .ollama ? "local" : provider.isAPIKey ? "key" : "plan",
            "connected": isConnected,
            "model": configuration.storedModel(for: provider),
            "effort": configuration.effort(for: provider),
            "base_url": baseURL(of: provider, in: configuration) ?? NSNull()
        ]
        fields["tool"] = AgentCLITool(provider: provider)?.displayName
        if provider == .ollama {
            fields["client"] = configuration.localAIClient.rawValue
            fields["clients"] = LocalAIClient.allCases.map { ["id": $0.rawValue, "name": $0.title, "base_url": $0.defaultBaseURL] }
        }
        guard isConnected else { return fields }
        let account = store.account(provider)
        (fields["status"], fields["problem"]) = name(of: account.status)
        fields["email"] = account.email
        fields["plan"] = account.plan
        fields["detail"] = account.detail
        fields["models"] = store.models(for: provider).map { model in
            [
                "id": model.id, "name": model.name, "context": model.contextWindow ?? NSNull(),
                "efforts": model.efforts.map { ["id": $0, "name": AIModelEfforts.title($0)] }
            ] as [String: Any]
        }
        fields["usage"] = store.usage[provider]?.windows(at: Date()).map { window in
            [
                "name": window.span.title, "used": window.used,
                "resets_at": window.resetsAt.map { Int($0.timeIntervalSince1970) } ?? NSNull()
            ] as [String: Any]
        }
        return fields
    }

    private static func name(of status: AIAccountStore.Status) -> (String, String?) {
        switch status {
        case .checking: return ("checking", nil)
        case .ready: return ("ready", nil)
        case .signedOut: return ("signed_out", nil)
        case .missingTool: return ("missing_tool", nil)
        case .unreachable: return ("unreachable", nil)
        case .failed(let message): return ("failed", message)
        }
    }

    private static func baseURL(of provider: AIProviderType, in configuration: AIProviderConfiguration) -> String? {
        switch provider {
        case .anthropic: return configuration.anthropicBaseURL
        case .openaiAPI: return configuration.openAIBaseURL
        case .compatible: return configuration.compatibleBaseURL
        case .ollama: return configuration.ollamaBaseURL
        case .claude, .chatgpt, .cursor, .gemini, .openRouter: return nil
        }
    }

    /// The state now and after every change, wherever it was made.
    private static func watch(_ request: DeckClipRequest) async throws -> [String: Any] {
        try await requireHistoryAccess()
        let store = AIAccountStore.shared
        store.refreshAll()
        request.event("state", state())
        let (changes, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let account = store.objectWillChange.sink { _ in signal.yield() }
        let settings = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).sink { @Sendable _ in signal.yield() }
        defer {
            account.cancel()
            settings.cancel()
        }
        var last = state() as NSDictionary
        for await _ in changes {
            // Changes come in bursts and are announced just before they happen.
            try await Task.sleep(for: .milliseconds(80))
            guard DeckUserDefaults.cliBridgeEnabled else { throw DeckClipRefusal.turnedOff }
            let candidate = state() as NSDictionary
            guard candidate != last else { continue }
            // Only re-authenticate when account state actually changed and cached auth expired (CLI-16).
            if DeckUserDefaults.securityModeEnabled, !SecurityService.shared.isRecentlyAuthenticated {
                try await requireHistoryAccess()
            }
            guard DeckUserDefaults.cliBridgeEnabled else { throw DeckClipRefusal.turnedOff }
            let current = state() as NSDictionary
            guard current != last else { continue }
            last = current
            request.event("state", current as? [String: Any] ?? [:])
        }
        return [:]
    }

    // MARK: - Choosing a model

    private static func provider(_ request: DeckClipRequest) throws -> AIProviderType {
        let name = try request.requiredString("provider").lowercased()
        let aliases: [String: AIProviderType] = ["openai": .openaiAPI, "compatible": .compatible, "local": .ollama, "google": .gemini, "antigravity": .gemini]
        guard let provider = AIProviderType(rawValue: name) ?? aliases[name] else {
            throw DeckClipRefusal.notFound(String(format: NSLocalizedString("找不到 AI 账户“%@”。", comment: "DeckClip: unknown AI account"), name))
        }
        return provider
    }

    /// The model a request names with `provider`, `model` and `effort`; nil when it names none.
    static func choice(_ request: DeckClipRequest) throws -> AIModelChoice? {
        let store = AIAccountStore.shared
        guard request.string("provider") != nil || request.string("model") != nil || request["effort"] != nil else { return nil }
        var choice = store.selection
        let named = request.string("provider") == nil ? nil : try provider(request)
        if let named, named != choice.provider {
            choice = AIModelChoice(provider: named, model: "", effort: AIProviderConfiguration.fromUserDefaults().effort(for: named))
            choice.model = AIProviderConfiguration.fromUserDefaults().storedModel(for: named)
        }
        if let typed = request.string("model") {
            let searched = named.map { [$0] } ?? ([choice.provider] + store.providers.filter { $0 != choice.provider })
            let matcher = AIModelNameMatcher(accounts: searched.map { ($0, store.models(for: $0)) })
            switch matcher.match(typed) {
            case .found(let provider, let model):
                if provider != choice.provider { choice.effort = AIProviderConfiguration.fromUserDefaults().effort(for: provider) }
                choice.provider = provider
                choice.model = model
            case .ambiguous(let names):
                throw DeckClipRefusal(
                    code: "AMBIGUOUS",
                    message: String(
                        format: NSLocalizedString("多个模型与“%@”匹配：%@", comment: "DeckClip: several models match"), typed, names.prefix(8).joined(separator: ", ")))
            case .none where typed.lowercased() == "default":
                choice.model = ""
            case .none:
                // Servers with their own model names, and lists that are not complete.
                guard choice.provider.isAPIKey || choice.provider == .ollama else {
                    throw DeckClipRefusal.notFound(String(format: NSLocalizedString("找不到模型“%@”。", comment: "DeckClip: unknown model"), typed))
                }
                choice.model = typed
            }
        }
        if let effort = request["effort"]?.stringValue { choice.effort = effort == "auto" ? "" : effort }
        let offered = store.models(for: choice.provider).first { $0.id == choice.model }?.efforts ?? []
        if !offered.contains(choice.effort) {
            guard request.string("effort") == nil || choice.effort.isEmpty else {
                throw DeckClipRefusal.badRequest(String(
                    format: NSLocalizedString("此模型支持的思考强度：%@", comment: "DeckClip: reasoning efforts of a model"), (["auto"] + offered).joined(separator: ", ")))
            }
            choice.effort = ""
        }
        return choice
    }

    // MARK: - Connecting

    /// ChatGPT signs in in the browser, while this request waits. The other plans sign in with their
    /// own command, which deckclip runs in its terminal before asking again.
    private static func signIn(_ request: DeckClipRequest) async throws -> [String: Any] {
        try await requireHistoryAccess()
        let provider = try provider(request)
        let store = AIAccountStore.shared
        if provider == .chatgpt {
            let login = try await AIOAuthService.shared.startBrowserLoginSession(openBrowser: !request.flag("no_browser"), allowManualBrowserFallback: true)
            request.event("sign_in", ["url": login.authorizeURL.absoluteString, "opened": login.browserOpened])
            _ = try await withTaskCancellationHandler {
                try await AIOAuthService.shared.waitForCurrentBrowserLogin()
            } onCancel: {
                Task { @MainActor in AIOAuthService.shared.cancelCurrentLogin() }
            }
            store.add(.chatgpt)
            return ["status": "ready"]
        }
        guard let tool = AgentCLITool(provider: provider) else {
            throw DeckClipRefusal.badRequest(NSLocalizedString("此账户需要使用 API 密钥连接。", comment: "DeckClip: the account needs an API key, not a sign-in"))
        }
        switch await store.addIfSignedIn(provider) {
        case .ready:
            return ["status": "ready"]
        case .missingTool:
            return ["status": "missing_tool", "tool": tool.displayName, "install": tool.installCommand]
        default:
            guard let executable = await AgentCLI.locate(tool) else { return ["status": "missing_tool", "tool": tool.displayName, "install": tool.installCommand] }
            return ["status": "signed_out", "tool": tool.displayName, "command": [executable.path] + tool.signInArguments]
        }
    }

    private static func saveKey(_ request: DeckClipRequest) async throws -> [String: Any] {
        try await requireHistoryAccess()
        let provider = try provider(request)
        guard provider.isAPIKey || provider == .ollama else {
            throw DeckClipRefusal.badRequest(NSLocalizedString("此账户需要登录，不使用 API 密钥。", comment: "DeckClip: the account signs in, it has no API key"))
        }
        let key = request.string("key") ?? ""
        guard provider == .ollama || !key.isEmpty else {
            throw DeckClipRefusal.badRequest(NSLocalizedString("API Key 不能为空", comment: "DeckClip login error: api key required"))
        }
        if let url = request.string("base_url") ?? (provider == .compatible ? AIProviderConfiguration.fromUserDefaults().compatibleBaseURL : nil) {
            _ = try AIEndpoint.url(baseURL: url, path: "models")
        }
        if provider == .ollama {
            var configuration = AIProviderConfiguration.fromUserDefaults()
            configuration.localAIClient = request.string("client").flatMap(LocalAIClient.init(rawValue:)) ?? configuration.localAIClient
            if request.string("base_url") == nil { configuration.ollamaBaseURL = configuration.localAIClient.defaultBaseURL }
            configuration.persistToUserDefaults()
        }
        guard AIAccountStore.shared.saveKey(key, baseURL: request.string("base_url"), for: provider) else {
            throw DeckClipRefusal(
                code: "FAILED", message: NSLocalizedString("无法保存到钥匙串。请重试。", comment: "AI settings: key save failed"))
        }
        // The key is saved either way; whether it works is worth knowing at once.
        do {
            return ["status": "ready", "models": try await AIModelLister.models(for: provider).count]
        } catch {
            return ["status": "saved", "problem": error.localizedDescription]
        }
    }
}
