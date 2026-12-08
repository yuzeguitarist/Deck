// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Deck as deckclip sees it, for isolated debug runs (DECK_MEMOPT_SCENARIO=deckclip).
// Fills the isolated history with a few clips, uses the OpenAI-compatible server at the address
// DECK_MEMOPT_FIXTURE as its AI account, and answers deckclip until standard input ends. A "p" there protects the history,
// an "o" opens it again. The socket and the token are under CFFIXED_USER_HOME; the preferences are put back when the run ends.

import Foundation

@MainActor
enum DeckClipHost {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static func run(server: String) async throws {
        guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], !home.isEmpty else {
            throw Failure(description: "set CFFIXED_USER_HOME to an empty folder; chats and the socket are kept there")
        }
        let domain = Bundle.main.bundleIdentifier ?? ""
        let savedPreferences = UserDefaults.standard.persistentDomain(forName: domain)
        defer {
            DeckClipSocketService.shared.stop()
            if let savedPreferences {
                UserDefaults.standard.setPersistentDomain(savedPreferences, forName: domain)
            } else {
                UserDefaults.standard.removePersistentDomain(forName: domain)
            }
            CFPreferencesAppSynchronize(domain as CFString)
        }

        UserDefaults.standard.set(true, forKey: "aiAccountsMigrated")
        DeckUserDefaults.aiConnectedProviders = [AIProviderType.ollama.rawValue]
        DeckUserDefaults.aiPermissionMode = .auto
        var configuration = AIProviderConfiguration.fromUserDefaults()
        configuration.providerType = .ollama
        configuration.localAIClient = .openAICompatible
        configuration.ollamaBaseURL = server
        configuration.persistToUserDefaults()
        AIAccountStore.shared.refreshAll(forceModels: true)

        try await addClips()
        DeckUserDefaults.cliBridgeEnabled = true
        DeckClipAuth.writeLocaleFile()
        // Off and on again at once, as when one AI agent ends and the next begins.
        DeckClipSocketService.shared.updateRunning()
        DeckClipSocketService.shared.stop()
        DeckClipSocketService.shared.updateRunning()
        print("DECKCLIP_READY \(DeckClipSocketService.socketPath)")
        for try await byte in FileHandle.standardInput.bytes {
            MemOptIsolation.isProtected = byte == UInt8(ascii: "p")
            print("DECKCLIP_PROTECTED \(MemOptIsolation.isProtected)")
        }
    }

    /// Fills the isolated history.
    static func addClips() async throws {
        for (index, clip) in clips.enumerated() {
            let item = ClipboardItem(
                pasteboardType: .string, data: Data(clip.text.utf8), previewData: Data(clip.text.prefix(250).utf8),
                timestamp: Int64(Date().timeIntervalSince1970) - Int64((clips.count - index) * 1300),
                appPath: clip.app, appName: clip.appName, searchText: clip.text, contentLength: clip.text.utf16.count, tagId: -1)
            guard await DeckSQLManager.shared.insert(item: item, scheduleSemanticEmbedding: false) > 0 else {
                throw Failure(description: "could not store a clip")
            }
        }
    }

    private static let clips: [(text: String, app: String, appName: String)] = [
        ("Invoice B42, due 12 December: 1,280.00 EUR", "/System/Applications/Mail.app", "Mail"),
        ("https://deckclip.app/docs/automation/cli", "/Applications/Safari.app", "Safari"),
        ("func greet(_ name: String) -> String {\n    \"Hello, \\(name)\"\n}", "/Applications/Xcode.app", "Xcode"),
        ("会议纪要：周五之前确认报价，下周二开始排期。\n负责人：小林", "/System/Applications/Notes.app", "Notes"),
        ("ssh deploy@203.0.113.7 -p 2222", "/System/Applications/Utilities/Terminal.app", "Terminal"),
        ("#FF6B35", "/Applications/Figma.app", "Figma"),
        ("Meeting notes\n\nAgreed to ship the invoice template on Friday.\nBudget stays at 4,000 EUR.", "/System/Applications/Notes.app", "Notes")
    ]
}
#endif
