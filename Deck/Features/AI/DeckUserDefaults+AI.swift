// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import SwiftUI

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.aiProviderType.rawValue, defaultValue: "openai_api")
    static var aiProviderType: String

    @UserDefault(key: PrefKey.aiOpenAIBaseURL.rawValue, defaultValue: "https://api.openai.com/v1")
    static var aiOpenAIBaseURL: String

    @UserDefault(key: PrefKey.aiOpenAIModel.rawValue, defaultValue: "")
    static var aiOpenAIModel: String

    @UserDefault(key: PrefKey.aiAnthropicBaseURL.rawValue, defaultValue: "https://api.anthropic.com/v1")
    static var aiAnthropicBaseURL: String

    @UserDefault(key: PrefKey.aiAnthropicModel.rawValue, defaultValue: "")
    static var aiAnthropicModel: String

    @UserDefault(key: PrefKey.aiAnthropicEffort.rawValue, defaultValue: "")
    static var aiAnthropicEffort: String

    @UserDefault(key: PrefKey.aiOllamaBaseURL.rawValue, defaultValue: "http://localhost:11434")
    static var aiOllamaBaseURL: String

    @UserDefault(key: PrefKey.aiOllamaModel.rawValue, defaultValue: "")
    static var aiOllamaModel: String

    @UserDefault(key: PrefKey.aiLocalAIClient.rawValue, defaultValue: "ollama")
    static var aiLocalAIClient: String

    @UserDefault(key: PrefKey.aiModelCatalogVersion.rawValue, defaultValue: 0)
    static var aiModelCatalogVersion: Int

    /// Empty: the newest model of the provider's own list.
    @UserDefault(key: PrefKey.aiChatGPTModel.rawValue, defaultValue: "")
    static var aiChatGPTModel: String

    @UserDefault(key: PrefKey.aiChatGPTEffort.rawValue, defaultValue: "")
    static var aiChatGPTEffort: String

    @UserDefault(key: PrefKey.aiClaudeModel.rawValue, defaultValue: "")
    static var aiClaudeModel: String

    @UserDefault(key: PrefKey.aiClaudeEffort.rawValue, defaultValue: "")
    static var aiClaudeEffort: String

    @UserDefault(key: PrefKey.aiCursorModel.rawValue, defaultValue: "")
    static var aiCursorModel: String

    @UserDefault(key: PrefKey.aiGeminiModel.rawValue, defaultValue: "")
    static var aiGeminiModel: String

    @UserDefault(key: PrefKey.aiGeminiEffort.rawValue, defaultValue: "")
    static var aiGeminiEffort: String

    @UserDefault(key: PrefKey.aiOpenRouterModel.rawValue, defaultValue: "")
    static var aiOpenRouterModel: String

    @UserDefault(key: PrefKey.aiCompatibleBaseURL.rawValue, defaultValue: "")
    static var aiCompatibleBaseURL: String

    @UserDefault(key: PrefKey.aiCompatibleModel.rawValue, defaultValue: "")
    static var aiCompatibleModel: String

    /// Empty: smart rules use the chat model.
    @UserDefault(key: PrefKey.aiRulesProviderType.rawValue, defaultValue: "")
    static var aiRulesProviderType: String

    @UserDefault(key: PrefKey.aiRulesModel.rawValue, defaultValue: "")
    static var aiRulesModel: String

    @UserDefault(key: PrefKey.aiRulesEffort.rawValue, defaultValue: "")
    static var aiRulesEffort: String

    /// Providers the user added in AI settings, in the order they were added.
    @UserDefault(key: PrefKey.aiConnectedProviders.rawValue, defaultValue: [String]())
    static var aiConnectedProviders: [String]

    /// The last characters of each saved API key, so settings can show a key without reading the Keychain.
    @UserDefault(key: PrefKey.aiAPIKeyHints.rawValue, defaultValue: [String: String]())
    static var aiAPIKeyHints: [String: String]

    @UserDefault(key: PrefKey.aiMemoryEnabled.rawValue, defaultValue: true)
    static var aiMemoryEnabled: Bool

    @UserDefault(key: PrefKey.aiSessionContextEnabled.rawValue, defaultValue: true)
    static var aiSessionContextEnabled: Bool

    /// What the AI may do without asking, in the chat window and in deckclip.
    static var aiPermissionMode: AIPermissionMode {
        get { storage.string(forKey: PrefKey.aiPermissionMode.rawValue).flatMap(AIPermissionMode.init(rawValue:)) ?? .auto }
        set { setAIPermissionMode(newValue, at: Date()) }
    }

    /// The two choices change independently and can arrive out of order after a launch.
    @UserDefault(key: PrefKey.aiPermissionChangedAt.rawValue, defaultValue: 0.0)
    static var aiPermissionChangedAt: TimeInterval

    @UserDefault(key: PrefKey.aiModelChangedAt.rawValue, defaultValue: 0.0)
    static var aiModelChangedAt: TimeInterval

    static func setAIPermissionMode(_ mode: AIPermissionMode, at date: Date) {
        aiPermissionChangedAt = date.timeIntervalSince1970
        storage.set(mode.rawValue, forKey: PrefKey.aiPermissionMode.rawValue)
    }

    static var aiChatShortcut: KeyboardShortcut {
        get {
            guard let data = storage.data(forKey: PrefKey.aiChatShortcut.rawValue),
                  let shortcut = try? JSONDecoder().decode(KeyboardShortcut.self, from: data) else {
                var shortcut = KeyboardShortcut()
                shortcut.modifiers = [.option, .shift]
                shortcut.keyCode = KeyCode.space
                shortcut.displayKey = "Space"
                return shortcut
            }
            return shortcut
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            storage.set(data, forKey: PrefKey.aiChatShortcut.rawValue)
        }
    }
}
