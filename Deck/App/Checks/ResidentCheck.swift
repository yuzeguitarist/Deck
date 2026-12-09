// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// What Deck costs while it waits in the menu bar (DECK_MEMOPT_SCENARIO=resident).
// Starts the menu bar item and the clipboard watch as a launch does, copies texts and pictures to a
// pasteboard of its own, and prints memory, instructions and wake-ups after the launch, after every copy
// and while nothing happens. No shortcut, sound, network or other Mac is involved, and the preferences
// are put back when the run ends. Set DECK_MEMOPT_PASTEBOARD to a name, CFFIXED_USER_HOME to an empty
// folder and RESIDENT_PICTURES to two PNG files.

import AppKit

@MainActor
enum ResidentCheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static func run() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let name = environment["DECK_MEMOPT_PASTEBOARD"], environment["CFFIXED_USER_HOME"] != nil else {
            throw Failure(description: "set DECK_MEMOPT_PASTEBOARD to a name and CFFIXED_USER_HOME to an empty folder")
        }
        let domain = Bundle.main.bundleIdentifier ?? ""
        let savedPreferences = UserDefaults.standard.persistentDomain(forName: domain)
        defer {
            UserDefaults.standard.setPersistentDomain(savedPreferences ?? [:], forName: domain)
            CFPreferencesAppSynchronize(domain as CFString)
        }
        DeckUserDefaults.soundEnabled = false
        DeckUserDefaults.enableLinkPreview = false
        NSApp.setActivationPolicy(.accessory)
        AppDelegate.shared?.setupMenuBar()
        ClipboardService.shared.startListening()
        try await rest("launched", seconds: 5)

        let pasteboard = NSPasteboard(name: NSPasteboard.Name(name))
        // The pictures are read from files mapped from disk, so that making them costs this process nothing.
        let pictures = (environment["RESIDENT_PICTURES"] ?? "").split(separator: ":").compactMap {
            try? Data(contentsOf: URL(fileURLWithPath: String($0)), options: .alwaysMapped)
        }
        guard pictures.count >= 2 else { throw Failure(description: "set RESIDENT_PICTURES to two PNG files, separated by a colon") }
        let copies: [(String, (NSPasteboard) -> Void)] = [
            ("text", { $0.setString("A sentence that was copied while Deck waited in the menu bar.", forType: .string) }),
            ("long text", { $0.setString(String(repeating: "Line of a longer text that somebody copied. ", count: 2_000), forType: .string) }),
            ("picture", { $0.setData(pictures[0], forType: .png) }),
            ("text", { $0.setString("func copied() -> Bool { true }", forType: .string) }),
            ("picture", { $0.setData(pictures[1], forType: .png) }),
            ("text", { $0.setString("The last text of the run.", forType: .string) }),
        ]
        for (index, copy) in copies.enumerated() {
            let start = ProcessUsage.sample()
            pasteboard.clearContents()
            copy.1(pasteboard)
            // Long enough for the capture, the pictures' text recognition and what follows them.
            try await Task.sleep(for: .seconds(6))
            let used = ProcessUsage.sample().since(start)
            print(String(format: "RESIDENT copy %d (%@): %.1f M instructions, %.0f wake-ups, footprint %.1f MB",
                         index + 1, copy.0, used.instructions / 1_000_000, used.wakeups, used.footprint / 1_048_576))
        }
        try await rest("after copies", seconds: 30)
    }

    private static func rest(_ name: String, seconds: Double) async throws {
        try await Task.sleep(for: .seconds(3))
        let start = ProcessUsage.sample()
        try await Task.sleep(for: .seconds(seconds))
        print("RESIDENT \(name): " + ProcessUsage.sample().since(start).description)
    }
}
#endif
