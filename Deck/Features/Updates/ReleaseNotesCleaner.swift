// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum ReleaseNotesCleaner {
    static func clean(_ raw: String?) -> String? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }

        if text.hasPrefix("<p align=\"center\">") {
            let lines = text.components(separatedBy: .newlines)
            if let dividerIndex = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "---" }) {
                let trimmed = lines[(dividerIndex + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
        }

        return text
    }
}
