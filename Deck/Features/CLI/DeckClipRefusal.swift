// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Why Deck does not do what deckclip asked. The code is for scripts, the message for people.
nonisolated struct DeckClipRefusal: LocalizedError {
    let code: String
    let message: String

    var errorDescription: String? { message }

    static func badRequest(_ message: String) -> DeckClipRefusal {
        DeckClipRefusal(code: "BAD_REQUEST", message: message)
    }

    static func notFound(_ message: String) -> DeckClipRefusal {
        DeckClipRefusal(code: "NOT_FOUND", message: message)
    }

    static func unknownCommand(_ command: String) -> DeckClipRefusal {
        DeckClipRefusal(
            code: "UNKNOWN_COMMAND",
            message: String(format: NSLocalizedString("Unknown command: %@", comment: "DeckClip socket error: unknown command"), command)
        )
    }

    static let turnedOff = DeckClipRefusal(
        code: "CLI_DISABLED",
        message: NSLocalizedString("Deck CLI is turned off in Deck's settings", comment: "DeckClip socket error: the Deck CLI is turned off")
    )
}
