// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// What deckclip can ask Deck for. Each command gets the request and returns what deckclip is to
// know, or throws a DeckClipRefusal. The names are in deckclip-protocol's `cmd`.

import Foundation

@MainActor
enum DeckClipCommands {
    typealias Command = @MainActor (DeckClipRequest) async throws -> [String: Any]

    private static let commands: [String: Command] = [
        general, clipboard, plugins, accounts, chats
    ].reduce(into: [:]) { $0.merge($1) { first, _ in first } }

    static func run(_ request: DeckClipRequest) async throws -> [String: Any] {
        // The agents of AI chats reach Deck's tools also while the command line is off.
        if let command = agents[request.command] { return try await command(request) }
        guard DeckUserDefaults.cliBridgeEnabled else { throw DeckClipRefusal.turnedOff }
        guard let command = commands[request.command] else { throw DeckClipRefusal.unknownCommand(request.command) }
        return try await command(request)
    }

    private static let general: [String: Command] = [
        "health": { _ in
            ["version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""]
        },
        "panel": { request in
            switch request.string("action") ?? "toggle" {
            case "toggle": DeckCLIBridgeActions.togglePanel()
            case let other: throw DeckClipRefusal.badRequest("unknown panel action \(other)")
            }
            return [:]
        }
    ]

    /// A protected history opens only to the person at the Mac.
    static func requireHistoryAccess(allowCached: Bool = true) async throws {
        guard DeckUserDefaults.securityModeEnabled else { return }
        let reason = NSLocalizedString(
            "读取剪贴板历史", comment: "DeckClip socket authentication reason for reading clipboard history")
        guard await SecurityService.shared.authenticate(reason: reason, allowCached: allowCached) else {
            throw DeckClipRefusal(
                code: "AUTHENTICATION_REQUIRED",
                message: NSLocalizedString(
                    "若要读取剪贴板历史，请验证身份。", comment: "DeckClip socket error: clipboard history read requires authentication")
            )
        }
    }
}
