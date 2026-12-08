// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Chat window check for isolated debug runs (DECK_MEMOPT_SCENARIO=ai-chat).
// Takes the real chat window through its states with a stand-in for the model and fails when one
// of them is wrong. With DECK_MEMOPT_OUTPUT set to a folder it also writes a picture of each there.
// The window stays behind the desktop and never takes the keyboard. Chats are saved under the home
// folder, so the run needs CFFIXED_USER_HOME set to a folder of its own; preferences are put back.

import AppKit

@MainActor
enum AIChatWindowCheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    /// Behaves as the key window of the active app without being it. The keyboard stays with the person.
    final class StagePanel: AIChatPanel {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    static func run(output: String) async throws {
        guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], !home.isEmpty else {
            throw Failure(description: "set CFFIXED_USER_HOME to an empty folder; chats are saved under the home folder")
        }
        let domain = Bundle.main.bundleIdentifier ?? ""
        let savedPreferences = UserDefaults.standard.persistentDomain(forName: domain)
        defer {
            UserDefaults.standard.setPersistentDomain(savedPreferences ?? [:], forName: domain)
            CFPreferencesAppSynchronize(domain as CFString)
        }
        guard ScriptPluginService.shared.scriptsDirectoryURL.path.hasPrefix(home) else { throw Failure(description: "plugins would be saved outside of \(home)") }
        if ProcessInfo.processInfo.environment["DECK_MEMOPT_RUN"] == "try" { return try await trial() }
        // An exception ends the run instead of leaving it waiting.
        UserDefaults.standard.register(defaults: ["NSApplicationCrashOnExceptions": true])
        DeckUserDefaults.aiConnectedProviders = [AIProviderType.claude.rawValue]
        UserDefaults.standard.set(true, forKey: "aiAccountsMigrated")
        // Where a window was left before is of no interest.
        UserDefaults.standard.removeObject(forKey: "aiChatWindowPlaces")
        DeckUserDefaults.aiPermissionMode = .ask
        AIAccountStore.shared.select(AIModelChoice(provider: .claude, model: "opus", effort: "high"))

        NSApp.setActivationPolicy(.accessory)
        let standIn = StandInModel()
        AIService.shared.setProviderForTesting(standIn, for: .claude)
        let folder = output.isEmpty ? nil : URL(fileURLWithPath: output, isDirectory: true)
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try await AIChatStage(standIn: standIn, folder: folder).everything()
        AIService.shared.resetProvidersForTesting()
    }
}
#endif
