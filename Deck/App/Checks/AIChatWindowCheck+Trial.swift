// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

extension AIChatWindowCheck {
    /// Opens the window in front and leaves it to whoever started this, until the app is quit. The
    /// history and the chats are samples. The plans of this Mac's command-line agents answer; with
    /// DECK_DECKCLIP naming a deckclip they can use Deck's tools on the samples. deckclip itself works, too.
    static func trial() async throws {
        UserDefaults.standard.set(true, forKey: "aiAccountsMigrated")
        var providers: [AIProviderType] = []
        for tool in AgentCLITool.allCases where await AgentCLI.locate(tool) != nil { providers.append(tool.provider) }
        DeckUserDefaults.aiConnectedProviders = providers.map(\.rawValue)
        DeckUserDefaults.aiPermissionMode = .auto
        AIAccountStore.shared.select(AIModelChoice(provider: providers.first ?? .claude, model: "haiku", effort: ""))
        // A trial that is started again in the same folders goes on with what it has.
        let isNew = await AIService.shared.listConversations(query: "", cursor: nil, limit: 1).items.isEmpty
        if isNew { try await DeckClipHost.addClips() }
        DeckUserDefaults.cliBridgeEnabled = true
        DeckClipSocketService.shared.updateRunning()
        for (question, text) in isNew ? [("写个脚本整理剪贴板里的链接", codeAnswer), ("季度总结怎么写", answer)] : [] {
            var chat = AIConversation(provider: .claude, model: "haiku")
            chat.append(.user(text: question))
            chat.append(.assistant(text: text))
            try await AIConversationStore.shared.saveConversation(chat)
        }

        NSApp.setActivationPolicy(.regular)
        let menu = NSMenu()
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        NSApp.mainMenu = NSMenu()
        NSApp.mainMenu?.addItem(withTitle: "Deck", action: nil, keyEquivalent: "").submenu = menu
        let controller = AIChatWindowController.shared
        controller.show()
        // Put away, it comes back with a click on the Dock.
        for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) where !controller.isShown {
            controller.show()
        }
    }
}
#endif
