// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// A page a web search found.
nonisolated struct WebSearchResult: Equatable, Sendable {
    var title: String
    var url: String
    /// Only the day.
    var date: String?
    /// The passages that fit the search.
    var text: String

    /// The results in the text the service answers with: fields line by line, then the passages.
    static func read(_ answer: String) -> [WebSearchResult] {
        // Page text can contain a line like this, but not with a URL on the next one.
        let parts = ("\n" + answer).components(separatedBy: "\nTitle: ").dropFirst().reduce(into: [String]()) { parts, part in
            let isResult = part.components(separatedBy: "\n").dropFirst().first?.hasPrefix("URL: ") == true
            if isResult { parts.append(part) } else if !parts.isEmpty { parts[parts.count - 1] += "\nTitle: " + part }
        }
        return parts.map { part in
            let lines = part.components(separatedBy: "\n")
            func field(_ name: String) -> String? {
                let value = lines.prefix(8).first { $0.hasPrefix(name + ": ") }?.dropFirst(name.count + 2)
                return value.flatMap { $0.isEmpty || $0 == "N/A" ? nil : String($0) }
            }
            let start = lines.prefix(10).firstIndex { $0.hasPrefix("Highlights:") || $0.hasPrefix("Text:") }.map { $0 + 1 } ?? min(lines.count, 4)
            // Ellipses mark omissions between passages.
            var text: [String] = []
            for line in lines[start...].map({ $0.trimmingCharacters(in: .whitespaces) }) where line != "..." && line != "---" {
                if !line.isEmpty || text.last?.isEmpty == false { text.append(line) }
            }
            return WebSearchResult(
                title: lines[0], url: field("URL") ?? "", date: field("Published").map { String($0.prefix(10)) },
                text: text.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
