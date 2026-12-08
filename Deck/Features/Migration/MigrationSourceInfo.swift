// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// An app Deck imports the history of.
struct MigrationSourceInfo: Identifiable {
    let id: String
    let adapter: ClipboardMigrationAdapter
    let icon: String

    var displayName: String {
        switch id {
        case "maccy":
            return localizedName(
                key: "Migration.Source.Maccy",
                fallback: adapter.displayName,
                comment: "Migration source name: Maccy"
            )
        case "paste":
            return localizedName(
                key: "Migration.Source.Paste",
                fallback: adapter.displayName,
                comment: "Migration source name: Paste"
            )
        case "flycut":
            return localizedName(
                key: "Migration.Source.Flycut",
                fallback: adapter.displayName,
                comment: "Migration source name: Flycut"
            )
        case "pastebar":
            return localizedName(
                key: "Migration.Source.PasteBar",
                fallback: adapter.displayName,
                comment: "Migration source name: PasteBar"
            )
        case "cliperx":
            return localizedName(
                key: "Migration.Source.CliperX",
                fallback: adapter.displayName,
                comment: "Migration source name: CliperX"
            )
        default:
            return adapter.displayName
        }
    }

    private func localizedName(key: String, fallback: String, comment: String) -> String {
        let localized = NSLocalizedString(key, comment: comment)
        return localized == key ? fallback : localized
    }
}
