// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Security

/// What Deck leaves for deckclip in Application Support: the token both know, readable by its owner
/// alone, and the language Deck is in.
nonisolated enum DeckClipAuth {
    /// The token deckclip proves itself with, made anew each time Deck starts.
    static let token: String = {
        let token = randomBytes(32).base64EncodedString()
        saveToken(token)
        return token
    }()

    static var tokenFileURL: URL {
        folder.appendingPathComponent("deckclip_token", isDirectory: false)
    }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        precondition(status == errSecSuccess, "the system has no random bytes")
        return bytes
    }

    private static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Deck", isDirectory: true)
    }

    private static func saveToken(_ token: String) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Written to a new file that is private from the start, then moved into place.
            let temporary = folder.appendingPathComponent(".deckclip_token.\(UUID().uuidString)", isDirectory: false)
            guard FileManager.default.createFile(atPath: temporary.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600]),
                  rename(temporary.path, tokenFileURL.path) == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
        } catch {
            log.error("DeckClipAuth: failed to save token: \(error)")
        }
    }

    // MARK: - Locale File

    /// Write the app's current effective locale to disk so deckclip CLI can read it.
    /// Uses `Bundle.main.preferredLocalizations` as the source of truth (respects
    /// per-app language overrides and system language settings).
    static func writeLocaleFile() {
        let locale = resolveEffectiveLocale()
        let url = folder.appendingPathComponent("deckclip_locale", isDirectory: false)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(locale.utf8).write(to: url, options: [.atomic])
        } catch {
            log.error("DeckClipAuth: failed to write locale file: \(error)")
        }
    }

    /// Resolve the effective locale the app is currently using.
    private static func resolveEffectiveLocale() -> String {
        let candidates = Bundle.main.preferredLocalizations
        for candidate in candidates {
            let lower = candidate.lowercased()
            if lower.hasPrefix("zh-hant") || lower.hasPrefix("zh_hant") { return "zh-Hant" }
            if lower.hasPrefix("zh-hans") || lower.hasPrefix("zh_hans") || lower == "zh" { return "zh-Hans" }
            if lower.hasPrefix("en") { return "en" }
            if lower.hasPrefix("de") { return "de" }
            if lower.hasPrefix("fr") { return "fr" }
            if lower.hasPrefix("ja") { return "ja" }
            if lower.hasPrefix("ko") { return "ko" }
        }
        return "zh-Hans"
    }
}
