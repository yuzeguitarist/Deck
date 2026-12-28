// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// What a single line of Markdown says it is.
nonisolated enum MarkdownLine {
    struct Item: Equatable, Sendable {
        /// nil for a bullet.
        var number: Int?
        /// Whether a task is done; nil for an item that is not a task.
        var isChecked: Bool?
        var text: String
        /// Columns of white space before the marker.
        var column: Int
    }

    static func column(of line: String) -> Int {
        var column = 0
        for character in line {
            switch character {
            case " ": column += 1
            case "\t": column += 4
            default: return column
            }
        }
        return column
    }

    /// `line` has no white space around it.
    static func heading(_ line: String) -> (level: Int, text: String)? {
        guard line.hasPrefix("#") else { return nil }
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let markerEnd = line.index(line.startIndex, offsetBy: level)
        guard markerEnd < line.endIndex, line[markerEnd].isWhitespace else { return nil }

        var text = String(line[markerEnd...]).trimmingCharacters(in: .whitespaces)
        if text.count > 1, text.last == "#" {
            var closingCount = 0
            for character in text.reversed() {
                if character == "#" {
                    closingCount += 1
                } else {
                    break
                }
            }
            if closingCount > 0 {
                let closingStart = text.index(text.endIndex, offsetBy: -closingCount)
                if closingStart > text.startIndex,
                   text[text.index(before: closingStart)].isWhitespace {
                    text = String(text[..<closingStart]).trimmingCharacters(in: .whitespaces)
                }
            }
        }

        return (level, text.isEmpty ? line : text)
    }

    static func isRule(_ line: String) -> Bool {
        let stripped = line.filter { !$0.isWhitespace }
        guard stripped.count >= 3, let first = stripped.first else { return false }
        guard first == "-" || first == "*" || first == "_" else { return false }
        return stripped.allSatisfy { $0 == first }
    }

    static func quote(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(">") else { return nil }
        var content = trimmed
        content.removeFirst()
        if content.first?.isWhitespace == true {
            content.removeFirst()
        }
        return content
    }

    /// Whether a line right after an item, or after a line that continues it, still belongs to its text.
    static func continues(_ item: Item, _ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && column(of: line) > item.column && self.item(line) == nil && heading(trimmed) == nil && !isRule(trimmed)
            && quote(line) == nil && MarkdownCodeFence(opening: trimmed) == nil && !trimmed.hasPrefix("|") && !trimmed.hasPrefix("$$")
            && !trimmed.hasPrefix("\\[")
    }

    static func item(_ line: String) -> Item? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else { return nil }
        if ["-", "*", "+"].contains(first), trimmed.dropFirst().first?.isWhitespace == true {
            let content = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
            let task = task(content)
            return Item(number: nil, isChecked: task?.isChecked, text: task?.text ?? content, column: column(of: line))
        }

        let digits = trimmed.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 4 else { return nil }
        let markerIndex = trimmed.index(trimmed.startIndex, offsetBy: digits.count)
        guard markerIndex < trimmed.endIndex else { return nil }
        let marker = trimmed[markerIndex]
        guard marker == "." || marker == ")" else { return nil }
        let afterMarkerIndex = trimmed.index(after: markerIndex)
        guard afterMarkerIndex < trimmed.endIndex,
              trimmed[afterMarkerIndex].isWhitespace else { return nil }
        let content = String(trimmed[afterMarkerIndex...]).trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { return nil }
        return Item(number: Int(digits), isChecked: nil, text: content, column: column(of: line))
    }

    private static func task(_ content: String) -> (isChecked: Bool, text: String)? {
        guard content.count >= 4, content.first == "[" else { return nil }
        let markerIndex = content.index(after: content.startIndex)
        let marker = content[markerIndex]
        let closingIndex = content.index(after: markerIndex)
        guard closingIndex < content.endIndex, content[closingIndex] == "]" else { return nil }
        let afterClosingIndex = content.index(after: closingIndex)
        guard afterClosingIndex < content.endIndex,
              content[afterClosingIndex].isWhitespace else { return nil }

        let isChecked: Bool
        if marker == " " {
            isChecked = false
        } else if marker == "x" || marker == "X" {
            isChecked = true
        } else {
            return nil
        }

        let remaining = String(content[afterClosingIndex...]).trimmingCharacters(in: .whitespaces)
        guard !remaining.isEmpty else { return nil }
        return (isChecked, remaining)
    }

    /// Whether the line may still turn into something else than the text it shows now: a marker
    /// without what it marks, a fence whose language is being written, the first row of a table.
    static func isUndecided(_ line: String) -> Bool {
        guard let first = line.first else { return true }
        switch first {
        case "#":
            return line.allSatisfy { $0 == "#" } && line.count <= 6
        case "-", "*", "+", "_":
            let rest = line.drop { $0 == first }.trimmingCharacters(in: .whitespaces)
            if rest.isEmpty { return true }
            // "- [x" on its way to a task
            return line.dropFirst().first == " " && rest.first == "[" && rest.count <= 3
        case ">":
            return line.allSatisfy { $0 == ">" || $0 == " " }
        case "`", "~":
            return line.allSatisfy { $0 == first } || line.hasPrefix(String(repeating: first, count: 3))
        case "|", "\\":
            return true
        case "0"..."9" where first.isASCII:
            let rest = line.drop { $0.isASCII && $0.isNumber }
            return line.count - rest.count <= 4 && (rest.isEmpty || rest == "." || rest == ")" || rest == ". " || rest == ") ")
        default:
            return false
        }
    }
}
