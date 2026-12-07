// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// The text of a GitHub release as Deck shows it: without the banner, and only in the reader's
/// language when the release has its notes once per language (`scripts/release/notes.py`).
nonisolated enum ReleaseNotesCleaner {
    static func clean(_ raw: String?, language: String = Bundle.main.preferredLocalizations.first ?? "en") -> String? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        let notes = part(of: withoutBanner(text), for: language).trimmingCharacters(in: .whitespacesAndNewlines)
        return notes.isEmpty ? nil : notes
    }

    private static func withoutBanner(_ text: String) -> String {
        guard text.hasPrefix("<p align=\"center\">") else { return text }
        let lines = text.components(separatedBy: .newlines)
        guard let divider = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return text }
        return lines[(divider + 1)...].joined(separator: "\n")
    }

    /// Each language follows a comment that names it.
    private static func part(of text: String, for language: String) -> String {
        var parts: [String: String] = [:]
        for part in text.components(separatedBy: "<!-- deck-notes:").dropFirst() {
            let pieces = part.components(separatedBy: " -->")
            guard pieces.count > 1 else { continue }
            parts[pieces[0]] = pieces.dropFirst().joined(separator: " -->")
        }
        return parts[language.hasPrefix("zh") ? "zh-cn" : "en"] ?? parts.values.first ?? text
    }
}
