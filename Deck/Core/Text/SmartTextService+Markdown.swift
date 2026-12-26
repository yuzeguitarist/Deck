// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

// MARK: - Markdown Detection

extension SmartTextService {
    struct MarkdownSignals {
        let isMarkdown: Bool
        let isHighConfidence: Bool
    }

    nonisolated func isMarkdown(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return isMarkdown(trimmed, knownCodeLanguage: nil)
    }

    nonisolated func isMarkdown(_ text: String, knownCodeLanguage: CodeLanguage?) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            if let data = trimmed.data(using: .utf8),
               (try? JSONSerialization.jsonObject(with: data)) != nil {
                return false
            }
        }

        if knownCodeLanguage == .markdown {
            return true
        }

        let signals = detectMarkdownSignals(in: trimmed)
        let hasFencedCode = trimmed.contains("```") || trimmed.contains("~~~")
        if signals.isHighConfidence && (!hasShellStructuralEvidence(in: trimmed.lowercased()) || hasFencedCode) {
            return true
        }

        // Without any sign of Markdown the language, which takes longer to find, does not matter.
        guard signals.isMarkdown else { return false }

        // Exclude code only after Markdown has had a chance to prove itself structurally.
        // A weak Shell/TypeScript hit should not veto a real Markdown document.
        let language = knownCodeLanguage ?? detectCodeLanguage(in: trimmed)
        if let language, language != .markdown {
            return false
        }

        return true
    }

    nonisolated func detectMarkdownSignals(in text: String) -> MarkdownSignals {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return MarkdownSignals(isMarkdown: false, isHighConfidence: false)
        }
        guard hasMarkdownSyntaxMarker(in: trimmed) else {
            return MarkdownSignals(isMarkdown: false, isHighConfidence: false)
        }

        let lines = trimmed.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var headerLines = 0
        var listLines = 0
        var taskListLines = 0
        var quoteLines = 0
        var tableSeparatorLines = 0
        var fencedMarkerCount = 0
        var hrLines = 0
        var nonEmptyLines = 0
        var previousNonEmpty: String?

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            nonEmptyLines += 1

            if isFencedCodeMarker(line) {
                fencedMarkerCount += 1
            } else {
                if isAtxHeaderLine(line) {
                    headerLines += 1
                } else if let prev = previousNonEmpty, !prev.isEmpty, isSetextHeaderLine(line) {
                    headerLines += 1
                }

                if isBlockquoteLine(line) {
                    quoteLines += 1
                }
                if isTableSeparatorLine(line) {
                    tableSeparatorLines += 1
                }
                if isHorizontalRuleLine(line) {
                    hrLines += 1
                }
                if isTaskListLine(line) {
                    taskListLines += 1
                    listLines += 1
                } else if isListItemLine(line) {
                    listLines += 1
                }
            }

            previousNonEmpty = line
        }

        var strongHits = 0
        var weakHits = 0

        if headerLines >= 1 { strongHits += 1 }
        if quoteLines >= 2 { strongHits += 1 }
        if hrLines >= 1 { strongHits += 1 }
        if listLines >= 2 { weakHits += 1 }
        if listLines >= 5 { strongHits += 1 }

        if trimmed.contains("](") {
            let linkCount = countMatches(
                pattern: #"\[[^\]]+\]\((?:https?://|/|#)[^)]+\)"#,
                in: trimmed
            )
            if linkCount > 0 { strongHits += 1 }
        }

        if trimmed.contains("![") && trimmed.contains("](") {
            let imageCount = countMatches(
                pattern: #"\!\[[^\]]*\]\((?:https?://|/|#)[^)]+\)"#,
                in: trimmed
            )
            if imageCount > 0 { strongHits += 1 }
        }

        if trimmed.contains("`") {
            let inlineCodeCount = countMatches(pattern: #"`[^`\n]{2,}`"#, in: trimmed)
            if inlineCodeCount > 0 { weakHits += 1 }
        }

        var boldCount = 0
        if trimmed.contains("**") || trimmed.contains("__") {
            boldCount = countMatches(pattern: #"(?:\*\*|__)[^\s][^\n]{1,}?(?:\*\*|__)"#, in: trimmed)
            if boldCount > 0 { weakHits += 1 }
        }

        let highConfidence =
            fencedMarkerCount >= 1 ||
            tableSeparatorLines >= 1 ||
            taskListLines >= 1 ||
            headerLines >= 2 ||
            (headerLines >= 1 && listLines >= 1) ||
            (listLines >= 3 && listLines == nonEmptyLines)

        let isMarkdown =
            highConfidence ||
            (headerLines >= 1 && (nonEmptyLines >= 2 || trimmed.count >= 4)) ||
            (boldCount > 0 && nonEmptyLines <= 2) ||
            strongHits >= 2 ||
            (strongHits >= 1 && weakHits >= 1) ||
            (weakHits >= 3 && lines.count >= 3)

        return MarkdownSignals(isMarkdown: isMarkdown, isHighConfidence: highConfidence)
    }

    private nonisolated func hasMarkdownSyntaxMarker(in text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 33, 35, 41, 42, 43, 45, 46, 61, 62, 91, 93, 95, 96, 124, 126:
                return true
            default:
                continue
            }
        }
        return false
    }

    private nonisolated func isFencedCodeMarker(_ line: String) -> Bool {
        line.hasPrefix("```") || line.hasPrefix("~~~")
    }

    private nonisolated func isAtxHeaderLine(_ line: String) -> Bool {
        guard line.hasPrefix("#") else { return false }
        let count = line.prefix { $0 == "#" }.count
        guard count >= 1 && count <= 6 else { return false }
        let idx = line.index(line.startIndex, offsetBy: count)
        guard idx < line.endIndex else { return false }
        guard line[idx] == " " || line[idx] == "\t" else { return false }
        let rest = line[idx...].trimmingCharacters(in: .whitespaces)
        return !rest.isEmpty
    }

    private nonisolated func isSetextHeaderLine(_ line: String) -> Bool {
        guard line.count >= 3 else { return false }
        guard let first = line.first else { return false }
        guard first == "-" || first == "=" else { return false }
        return line.allSatisfy { $0 == first }
    }

    private nonisolated func isBlockquoteLine(_ line: String) -> Bool {
        guard line.hasPrefix(">") else { return false }
        let rest = line.dropFirst().trimmingCharacters(in: .whitespaces)
        return !rest.isEmpty
    }

    private nonisolated func isTaskListLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 6 else { return false }
        let bullets: Set<Character> = ["-", "*", "+"]
        guard let first = trimmed.first, bullets.contains(first) else { return false }
        let remainder = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
        guard remainder.hasPrefix("[") else { return false }
        guard let closing = remainder.dropFirst().first, closing == " " || closing == "x" || closing == "X" else {
            return false
        }
        guard remainder.dropFirst(2).first == "]" else { return false }
        let after = remainder.dropFirst(3).trimmingCharacters(in: .whitespaces)
        return !after.isEmpty
    }

    private nonisolated func isListItemLine(_ line: String) -> Bool {
        isUnorderedListLine(line) || isOrderedListLine(line)
    }

    private nonisolated func isUnorderedListLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2 else { return false }
        let bullets: Set<Character> = ["-", "*", "+"]
        guard let first = trimmed.first, bullets.contains(first) else { return false }
        let rest = trimmed.dropFirst()
        guard rest.first == " " || rest.first == "\t" else { return false }
        let content = rest.trimmingCharacters(in: .whitespaces)
        return !content.isEmpty
    }

    private nonisolated func isOrderedListLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let digits = trimmed.prefix { $0.isNumber }
        guard !digits.isEmpty && digits.count <= 3 else { return false }
        let idx = trimmed.index(trimmed.startIndex, offsetBy: digits.count)
        guard idx < trimmed.endIndex else { return false }
        let marker = trimmed[idx]
        guard marker == "." || marker == ")" else { return false }
        let rest = trimmed[trimmed.index(after: idx)...]
        guard rest.first == " " || rest.first == "\t" else { return false }
        let content = rest.trimmingCharacters(in: .whitespaces)
        return !content.isEmpty
    }

    private nonisolated func isTableSeparatorLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return false }

        var cells = trimmed.split(separator: "|", omittingEmptySubsequences: false)
        if let first = cells.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            cells.removeFirst()
        }
        if let last = cells.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            cells.removeLast()
        }

        guard cells.count >= 2 else { return false }
        for cell in cells {
            guard isTableSeparatorCell(cell) else { return false }
        }
        return true
    }

    private nonisolated func isHorizontalRuleLine(_ line: String) -> Bool {
        var marker: UInt32?
        var markerCount = 0

        for scalar in line.unicodeScalars {
            let value = scalar.value
            if value == 32 {
                continue
            }
            guard value == 45 || value == 42 || value == 95 else {
                return false
            }
            if let marker {
                guard marker == value else { return false }
            } else {
                marker = value
            }
            markerCount += 1
        }

        return markerCount >= 3
    }

    private nonisolated func isTableSeparatorCell(_ cell: Substring) -> Bool {
        let trimmed = cell.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }

        var dashCount = 0
        var seenDash = false
        var seenLeadingColon = false
        var seenTrailingColon = false

        for scalar in trimmed.unicodeScalars {
            switch scalar.value {
            case 45: // "-"
                guard !seenTrailingColon else { return false }
                seenDash = true
                dashCount += 1
            case 58: // ":"
                if !seenDash {
                    guard !seenLeadingColon else { return false }
                    seenLeadingColon = true
                } else if !seenTrailingColon {
                    seenTrailingColon = true
                } else {
                    return false
                }
            default:
                return false
            }
        }

        return dashCount >= 3
    }

    nonisolated func countMatches(
        pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> Int {
        guard let regex = self.regex(for: pattern, options: options) else { return 0 }
        return regex.numberOfMatches(in: text, range: NSRange(location: 0, length: text.utf16.count))
    }
    
    func renderMarkdownPreview(_ text: String) -> NSAttributedString {
        MarkdownPreviewRenderer.render(text).attributedContent
    }
}
