// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Filters diagnostics log lines to the requested time window and removes identifying local paths
/// and accidental bearer tokens before upload.
nonisolated enum DiagnosticsLogSanitizer {
    private static let maxLinesPerFile = 200
    private static let isoWithFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoWithoutFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    /// Selects important log lines whose leading ISO-8601 timestamp falls within `[from, to]`,
    /// sanitizes local user home paths and bearer tokens, and caps the result to the most recent 200 lines.
    static func filterAndSanitizeLines(
        _ content: String,
        from: Date,
        to: Date
    ) -> (lines: [String], truncatedByCount: Bool) {
        let rawLines = content.split(whereSeparator: \.isNewline)
        var matched: [String] = []
        matched.reserveCapacity(min(rawLines.count, maxLinesPerFile))

        for line in rawLines {
            guard isImportantLine(line) else { continue }
            guard let timestamp = parseLeadingTimestamp(line),
                  timestamp >= from,
                  timestamp <= to else {
                continue
            }
            matched.append(sanitizeLine(String(line)))
        }

        if matched.count > maxLinesPerFile {
            return (Array(matched.suffix(maxLinesPerFile)), true)
        }
        return (matched, false)
    }

    static func sanitizeLine(_ line: String) -> String {
        let homeScrubbed = scrubUserHomePaths(in: line)
        return scrubBearerTokens(in: homeScrubbed)
    }

    private static func isImportantLine(_ line: Substring) -> Bool {
        let hasLevel =
            line.range(of: "[WARNING]", options: .caseInsensitive) != nil ||
            line.range(of: "[ERROR]", options: .caseInsensitive) != nil
        if hasLevel { return true }

        return line.range(of: "CRASH", options: .caseInsensitive) != nil ||
            line.range(of: "FATAL", options: .caseInsensitive) != nil ||
            line.range(of: "EXCEPTION", options: .caseInsensitive) != nil
    }

    static func parseLeadingTimestamp(_ line: Substring) -> Date? {
        guard line.first == "[" else { return nil }
        let afterOpen = line.index(after: line.startIndex)
        guard let close = line[afterOpen...].firstIndex(of: "]") else { return nil }
        let token = String(line[afterOpen..<close])
        if let parsed = try? isoWithFractional.parse(token) {
            return parsed
        }
        return try? isoWithoutFractional.parse(token)
    }

    /// Replaces `/Users/<username>/` (and bare `/Users/<username>` path tokens) with `~/` / `~`.
    private static func scrubUserHomePaths(in text: String) -> String {
        let marker = "/Users/"
        guard text.contains(marker) else { return text }

        var output = String()
        output.reserveCapacity(text.count)
        var cursor = text.startIndex

        while let range = text.range(of: marker, range: cursor..<text.endIndex) {
            output.append(contentsOf: text[cursor..<range.lowerBound])
            let nameStart = range.upperBound
            var nameEnd = nameStart
            while nameEnd < text.endIndex && !isPathDelimiter(text[nameEnd]) {
                nameEnd = text.index(after: nameEnd)
            }
            if nameEnd > nameStart {
                output.append("~")
                cursor = nameEnd
            } else {
                output.append(contentsOf: text[range])
                cursor = range.upperBound
            }
        }
        output.append(contentsOf: text[cursor..<text.endIndex])
        return output
    }

    private static func isPathDelimiter(_ ch: Character) -> Bool {
        ch == "/" || ch == "\\" || ch.isWhitespace ||
            ch == "\"" || ch == "'" || ch == "," || ch == ";" ||
            ch == ")" || ch == "]" || ch == "}" || ch == ">" || ch == ":"
    }

    private static func scrubBearerTokens(in text: String) -> String {
        guard text.range(of: "Bearer ", options: .caseInsensitive) != nil else {
            return text
        }
        var output = String()
        output.reserveCapacity(text.count)
        var cursor = text.startIndex

        while let range = text.range(of: "Bearer ", options: .caseInsensitive, range: cursor..<text.endIndex) {
            output.append(contentsOf: text[cursor..<range.upperBound])
            var tokenEnd = range.upperBound
            while tokenEnd < text.endIndex && isBearerTokenChar(text[tokenEnd]) {
                tokenEnd = text.index(after: tokenEnd)
            }
            let tokenLength = text.distance(from: range.upperBound, to: tokenEnd)
            if tokenLength >= 8 {
                output.append("<redacted>")
                cursor = tokenEnd
            } else {
                cursor = range.upperBound
            }
        }
        output.append(contentsOf: text[cursor..<text.endIndex])
        return output
    }

    private static func isBearerTokenChar(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else {
            return false
        }
        switch scalar.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F, 0x7E, 0x2B, 0x2F, 0x3D:
            return true
        default:
            return false
        }
    }
}
