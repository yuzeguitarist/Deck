// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

/// Picture of the chat window, for the scenes of PanelPicture that have a conversation. The answers are written in the scene.
/// What they look up, the app really looks up in the isolated history.
@available(macOS 26.0, *)
@MainActor
enum ChatPicture {
    struct Turn: Decodable {
        var question: String
        /// What the answer searches the history for.
        var search: String?
        var answer: String

        var script: [AIChatWindowCheck.StandInModel.Step] {
            let search = search.map { AIChatWindowCheck.StandInModel.Step.call(AIToolCall(tool: "search_clipboard", parameters: ["query": .string($0)])) }
            return [search, .text(answer)].compactMap { $0 }
        }
    }

    /// Runs with a Claude account that answers from a script, and puts the preferences back.
    static func withStandIn(_ body: (AIChatWindowCheck.StandInModel) async throws -> Void) async throws {
        let domain = Bundle.main.bundleIdentifier ?? ""
        let savedPreferences = UserDefaults.standard.persistentDomain(forName: domain)
        defer { UserDefaults.standard.setPersistentDomain(savedPreferences ?? [:], forName: domain) }
        DeckUserDefaults.aiConnectedProviders = [AIProviderType.claude.rawValue]
        UserDefaults.standard.set(true, forKey: "aiAccountsMigrated")
        DeckUserDefaults.aiPermissionMode = .auto
        AIAccountStore.shared.select(AIModelChoice(provider: .claude, model: "opus", effort: "high"))
        // Known for good, so the plan of the person at this Mac is not asked for.
        AIAccountStore.shared.record(AIPlanUsage(windows: [], plan: nil, readAt: .distantFuture), for: .claude)

        let standIn = AIChatWindowCheck.StandInModel()
        AIService.shared.setProviderForTesting(standIn, for: .claude)
        try await body(standIn)
    }

    static func run(_ turns: [Turn], size: CGSize, isDark: Bool, over backdrop: NSImage, output: String) async throws {
        try await withStandIn { try await take(turns, size: size, isDark: isDark, over: backdrop, output: output, standIn: $0) }
    }

    private static func take(
        _ turns: [Turn], size: CGSize, isDark: Bool, over backdrop: NSImage, output: String, standIn: AIChatWindowCheck.StandInModel
    ) async throws {
        AIChatMotion.isReducedInCheck = true
        let stage = AIChatStage(standIn: standIn, folder: nil)
        let panel = stage.panel
        panel.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        stage.show()
        for turn in turns {
            try await stage.ask(turn.question, turn.script)
        }
        // The button that pastes shows an app that comes with macOS, not the one the person is using.
        stage.model.targetApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        // The appearance fades in, and the window grows with the last answer.
        try await Task.sleep(for: .seconds(2))

        guard panel.backingScaleFactor == 2 else { throw PanelPicture.Failure(description: "the picture needs a Retina display as the main display") }
        let window = panel.frame
        let frame = CGRect(x: (window.midX - size.width / 2).rounded(), y: (window.midY - size.height / 2).rounded(), width: size.width, height: size.height)
        try await AIChatWindowCheck.picture(
            of: panel, in: frame, over: backdrop.cgImage(forProposedRect: nil, context: nil, hints: nil), to: URL(fileURLWithPath: output)
        )
    }
}
#endif
