// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// What Deck does while nobody uses it (DECK_MEMOPT_SCENARIO=idle).
// Opens its windows behind the desktop, closes each, and fails when the process still wakes up afterwards.
// Chats and settings pages write files, so the run needs CFFIXED_USER_HOME set to a folder of its own.

import AppKit

@MainActor
enum IdleCheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    /// More than this means that something still runs.
    private static let mostWakeups = 2.0
    private static var busy: [String] = []

    static func run() async throws {
        guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], !home.isEmpty else {
            throw Failure(description: "set CFFIXED_USER_HOME to an empty folder; windows save files under the home folder")
        }
        let domain = Bundle.main.bundleIdentifier ?? ""
        let savedPreferences = UserDefaults.standard.persistentDomain(forName: domain)
        defer {
            UserDefaults.standard.setPersistentDomain(savedPreferences ?? [:], forName: domain)
            CFPreferencesAppSynchronize(domain as CFString)
        }
        NSApp.setActivationPolicy(.accessory)
        try await rest("launched")
        try await chat()
        try await settings()
        guard busy.isEmpty else { throw Failure(description: "still busy after: " + busy.joined(separator: ", ")) }
    }

    private static func chat() async throws {
        DeckUserDefaults.aiConnectedProviders = [AIProviderType.claude.rawValue]
        UserDefaults.standard.set(true, forKey: "aiAccountsMigrated")
        AIAccountStore.shared.select(AIModelChoice(provider: .claude, model: "opus", effort: "high"))
        let standIn = AIChatWindowCheck.StandInModel()
        AIService.shared.setProviderForTesting(standIn, for: .claude)
        defer { AIService.shared.resetProvidersForTesting() }

        let stage = AIChatStage(standIn: standIn, folder: nil)
        stage.panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        stage.panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        stage.show()
        for question in ["One", "Two", "Three"] {
            try await stage.ask(question, .text(AIChatWindowCheck.answer + "\n\n" + AIChatWindowCheck.codeAnswer))
        }
        try await rest("chat, open", isOver: false)
        stage.controller.hide(returnsFocus: false)
        try await rest("chat")
        // What happens when it was away for ten minutes.
        stage.model.startAfresh()
        stage.controller.content.composer.field.textTop += 1
        try await rest("chat, put down")
    }

    private static func settings() async throws {
        try await openAndCloseSettings()
        // Wait for the window's deferred content/window teardown before measuring what remains.
        try await Task.sleep(for: .seconds(5))
        try await rest("settings")
    }

    private static func openAndCloseSettings() async throws {
        guard let window = SettingsWindowController.shared.window else { throw Failure(description: "settings window missing") }
        SettingsWindowCheck.showBehindDesktop(window)
        try await rest("settings, open", isOver: false)
        window.close()
    }

    /// Waits until what was begun is done, and measures what is left.
    private static func rest(_ name: String, isOver: Bool = true) async throws {
        try await Task.sleep(for: .seconds(3))
        let start = ProcessUsage.sample()
        try await Task.sleep(for: .seconds(5))
        let used = ProcessUsage.sample().since(start)
        print("IDLE \(name): \(used.description)")
        if isOver, used.wakeups / used.seconds > mostWakeups { busy.append(name) }
    }
}
#endif
