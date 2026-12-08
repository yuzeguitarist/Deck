// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

extension AIProviderType {
    /// The account's name in settings.
    var settingsTitle: String {
        switch self {
        case .ollama:
            return LocalAIClient(rawValue: DeckUserDefaults.aiLocalAIClient)?.title ?? displayName
        default:
            return displayName
        }
    }

    var isAPIKey: Bool {
        self == .anthropic || self == .openaiAPI || self == .openRouter || self == .compatible
    }

    /// The command-line tool behind a plan, by the name people know it.
    var toolName: String? {
        AgentCLITool(provider: self)?.displayName
    }

    /// The provider's own apps, in the order they are looked for.
    private var appBundleIdentifiers: [String] {
        switch self {
        case .claude: return ["com.anthropic.claudefordesktop"]
        case .chatgpt: return ["com.openai.chat", "com.openai.codex"]
        case .cursor: return ["com.todesktop.230313mzl4w4u92"]
        case .gemini: return ["com.google.GeminiMacOS", "com.google.antigravity"]
        case .ollama: return LocalAIClient.configured.bundleIdentifier.map { [$0] } ?? []
        case .anthropic, .openaiAPI, .openRouter, .compatible: return []
        }
    }

    var iconSource: SettingsItemIcon.Source {
        switch self {
        case .claude:
            return .firstApp(bundleIdentifiers: appBundleIdentifiers, fallback: .asset("AIProviderAnthropic", background: "D97757"))
        case .chatgpt:
            return .firstApp(bundleIdentifiers: appBundleIdentifiers, fallback: .asset("AIProviderOpenAI", background: "0F0F10"))
        case .cursor:
            return .firstApp(bundleIdentifiers: appBundleIdentifiers, fallback: .tile(symbol: "cube.fill", top: "3A3A3C", bottom: "1C1C1E"))
        case .gemini:
            return .firstApp(bundleIdentifiers: appBundleIdentifiers, fallback: .tile(symbol: "sparkle", top: "6EA8FF", bottom: "7C5CF0"))
        case .anthropic:
            return .tile(symbol: "key.fill", top: "E39A7C", bottom: "C9643F")
        case .openaiAPI:
            return .tile(symbol: "key.fill", top: "4A4A4F", bottom: "1C1C1E")
        case .openRouter:
            return .mark("AIProviderOpenRouter", background: "7624F4")
        case .compatible:
            return .tile(symbol: "key.fill", top: "7B8794", bottom: "4B5563")
        case .ollama:
            return LocalAIClient.configured.iconSource
        }
    }

    /// A small icon for menus: the app's icon when installed, else its mark or a symbol.
    var menuIcon: SettingsMenuIcon {
        if let image = appBundleIdentifiers.lazy.compactMap({ SettingsAppIcons.icon(bundleIdentifier: $0, path: nil) }).first {
            return .image(image)
        }
        switch self {
        case .claude, .anthropic: return .asset("AIProviderAnthropic")
        case .chatgpt, .openaiAPI: return .asset("AIProviderOpenAI")
        case .ollama: return LocalAIClient.configured.mark
        case .cursor: return .symbol("cube")
        case .gemini: return .symbol("sparkle")
        case .openRouter: return .asset("AIProviderOpenRouter")
        case .compatible: return .symbol("key")
        }
    }
}

extension LocalAIClient {
    /// The local client the settings were saved with.
    static var configured: LocalAIClient {
        LocalAIClient(rawValue: DeckUserDefaults.aiLocalAIClient) ?? .ollama
    }

    var bundleIdentifier: String? {
        switch self {
        case .ollama: return "com.electron.ollama"
        case .lmStudio: return "ai.elementlabs.lmstudio"
        case .openAICompatible: return nil
        }
    }

    /// What stands for the client when its app is not installed.
    var mark: SettingsMenuIcon {
        switch self {
        case .ollama: return .asset("AIProviderOllama")
        case .lmStudio: return .symbol("cpu")
        case .openAICompatible: return .symbol("server.rack")
        }
    }

    var menuIcon: SettingsMenuIcon {
        SettingsAppIcons.icon(bundleIdentifier: bundleIdentifier, path: nil).map { .image($0) } ?? mark
    }

    var iconSource: SettingsItemIcon.Source {
        let apps = bundleIdentifier.map { [$0] } ?? []
        switch self {
        case .ollama:
            return .firstApp(bundleIdentifiers: apps, fallback: .asset("AIProviderOllama", background: "1C1C1E"))
        case .lmStudio:
            return .firstApp(bundleIdentifiers: apps, fallback: .tile(symbol: "cpu", top: "8B7CF8", bottom: "5B4BD8"))
        case .openAICompatible:
            return .tile(symbol: "server.rack", top: "7B8794", bottom: "4B5563")
        }
    }
}
