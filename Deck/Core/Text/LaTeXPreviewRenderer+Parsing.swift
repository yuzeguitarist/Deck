// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension LaTeXPreviewRenderer {
    nonisolated static func parseInlineMath(
        in text: String,
        at index: String.Index
    ) -> (expression: String, endIndex: String.Index)? {
        guard index < text.endIndex else { return nil }

        if hasPrefix("\\(", in: text, at: index) {
            let expressionStart = text.index(index, offsetBy: 2)
            guard let closing = boundedRange(
                of: "\\)",
                in: text,
                from: expressionStart,
                maxCharacters: maxInlineMathCharacters
            ) else { return nil }
            let expression = String(text[expressionStart..<closing.lowerBound])
            guard looksLikeMathExpression(expression, acceptsSingleIdentifier: true) else { return nil }
            return (expression, closing.upperBound)
        }

        guard text[index] == "$",
              !hasPrefix("$$", in: text, at: index),
              !isEscapedDollar(in: text, at: index) else {
            return nil
        }

        let expressionStart = text.index(after: index)
        guard expressionStart < text.endIndex,
              !text[expressionStart].isWhitespace,
              let closing = closingDollar(in: text, from: expressionStart, maxCharacters: maxInlineMathCharacters),
              closing > expressionStart else {
            return nil
        }

        let beforeClosing = text.index(before: closing)
        guard !text[beforeClosing].isWhitespace else { return nil }

        let expression = String(text[expressionStart..<closing])
        guard looksLikeMathExpression(expression, acceptsSingleIdentifier: true) else { return nil }
        return (expression, text.index(after: closing))
    }

    nonisolated static func parseBareInlineMathCommand(
        in text: String,
        at index: String.Index
    ) -> (expression: String, endIndex: String.Index)? {
        guard index < text.endIndex,
              text[index] == "\\",
              let command = readCommand(in: text, at: index),
              isMathCommandName(command.name),
              command.name != "\\",
              command.name != ",",
              command.name != ";",
              command.name != ":",
              command.name != "!" else {
            return nil
        }

        var cursor = command.endIndex
        switch command.name {
        case "frac", "dfrac", "tfrac", "binom", "dbinom", "tbinom":
            guard let numerator = parseRequiredGroup(in: text, from: cursor),
                  let denominator = parseRequiredGroup(in: text, from: numerator.endIndex) else {
                return nil
            }
            cursor = denominator.endIndex
        case "sqrt":
            if let optionalDegree = parseOptionalGroup(in: text, from: cursor) {
                cursor = optionalDegree.endIndex
            }
            guard let body = parseRequiredGroup(in: text, from: cursor) else {
                return nil
            }
            cursor = body.endIndex
        case let name where accentCommandNames.contains(name):
            guard let body = parseRequiredGroup(in: text, from: cursor) else {
                return nil
            }
            cursor = body.endIndex
        case let name where physicsCommandNames.contains(name):
            guard let first = parseOptionalOrRequiredGroup(in: text, from: cursor) else {
                return nil
            }
            cursor = first.endIndex
            if name == "dv" || name == "pdv",
               let second = parseOptionalOrRequiredGroup(in: text, from: cursor) {
                cursor = second.endIndex
            }
        case "begin":
            guard let environment = parseRequiredGroup(in: text, from: cursor),
                  mathEnvironmentNames.contains(environment.content),
                  let closingRange = text.range(of: "\\end{\(environment.content)}", range: environment.endIndex..<text.endIndex) else {
                return nil
            }
            cursor = closingRange.upperBound
        default:
            if mathWrapperCommandNames.contains(command.name),
               let body = parseRequiredGroup(in: text, from: cursor) {
                cursor = body.endIndex
            }
        }

        while cursor < text.endIndex {
            let character = text[cursor]
            if character == "^" || character == "_" {
                let scriptStart = text.index(after: cursor)
                if let script = parseRequiredGroup(in: text, from: scriptStart) {
                    cursor = script.endIndex
                    continue
                }
                break
            }
            break
        }

        let expression = String(text[index..<cursor])
        guard looksLikeMathExpression(expression, acceptsSingleIdentifier: true) else { return nil }
        return (expression, cursor)
    }

    nonisolated static func parseDisplayMathBlock(
        lines: [String],
        startIndex: Int
    ) -> (expression: String, sourceLineCount: Int)? {
        guard startIndex < lines.count else { return nil }
        let line = lines[startIndex]
        let trimmed = line.trimmingCharacters(in: .whitespaces)

        if trimmed.hasPrefix("$$") {
            return parseDelimitedDisplayBlock(
                lines: lines,
                startIndex: startIndex,
                opening: "$$",
                closing: "$$"
            )
        }

        if trimmed.hasPrefix("\\[") {
            return parseDelimitedDisplayBlock(
                lines: lines,
                startIndex: startIndex,
                opening: "\\[",
                closing: "\\]"
            )
        }

        if let environment = mathEnvironmentName(fromBeginLine: trimmed) {
            return parseEnvironmentDisplayBlock(
                lines: lines,
                startIndex: startIndex,
                environment: environment
            )
        }

        return nil
    }

    nonisolated static func parseStandaloneMathLine(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              trimmed.utf16.count <= maxFormulaCharacters,
              trimmed.range(of: "`") == nil else {
            return nil
        }

        if trimmed.hasPrefix("\\[") ||
            trimmed.hasPrefix("$$") ||
            mathEnvironmentName(fromBeginLine: trimmed) != nil {
            return nil
        }

        guard countLatexCommands(in: trimmed) > 0 else {
            return nil
        }

        // Bare LaTeX is enabled only when the whole line is a formula, so a stray backslash in prose is not rendered.
        let lettersOutsideCommands = strippedLatexCommands(from: trimmed)
        if looksLikeProse(lettersOutsideCommands) {
            return nil
        }

        guard looksLikeMathExpression(trimmed, acceptsSingleIdentifier: true) else {
            return nil
        }

        return trimmed
    }

    private nonisolated static func parseDelimitedDisplayBlock(
        lines: [String],
        startIndex: Int,
        opening: String,
        closing: String
    ) -> (expression: String, sourceLineCount: Int)? {
        let firstLine = lines[startIndex]
        guard let openingRange = firstLine.range(of: opening) else { return nil }
        let firstBodyStart = openingRange.upperBound
        if let sameLineClose = firstLine.range(of: closing, range: firstBodyStart..<firstLine.endIndex) {
            let suffix = firstLine[sameLineClose.upperBound...].trimmingCharacters(in: .whitespaces)
            guard suffix.isEmpty else { return nil }
            let expression = String(firstLine[firstBodyStart..<sameLineClose.lowerBound])
            guard looksLikeMathExpression(expression, acceptsSingleIdentifier: true) else { return nil }
            return (expression, 1)
        }

        var parts: [String] = [String(firstLine[firstBodyStart...])]
        var index = startIndex + 1
        while index < lines.count, index - startIndex <= maxDisplayMathLines {
            let line = lines[index]
            if let closingRange = line.range(of: closing) {
                let suffix = line[closingRange.upperBound...].trimmingCharacters(in: .whitespaces)
                guard suffix.isEmpty else { return nil }
                parts.append(String(line[..<closingRange.lowerBound]))
                let expression = parts.joined(separator: "\n")
                guard looksLikeMathExpression(expression, acceptsSingleIdentifier: true) else { return nil }
                return (expression, index - startIndex + 1)
            }
            parts.append(line)
            index += 1
        }

        return nil
    }

    private nonisolated static func parseEnvironmentDisplayBlock(
        lines: [String],
        startIndex: Int,
        environment: String
    ) -> (expression: String, sourceLineCount: Int)? {
        let closing = "\\end{\(environment)}"
        let firstLine = lines[startIndex]
        guard let beginRange = firstLine.range(of: "\\begin{\(environment)}") else { return nil }
        let firstBodyStart = beginRange.upperBound
        if let sameLineClose = firstLine.range(of: closing, range: firstBodyStart..<firstLine.endIndex) {
            let suffix = firstLine[sameLineClose.upperBound...].trimmingCharacters(in: .whitespaces)
            guard suffix.isEmpty else { return nil }
            return (String(firstLine[firstBodyStart..<sameLineClose.lowerBound]), 1)
        }

        var parts: [String] = [String(firstLine[firstBodyStart...])]
        var index = startIndex + 1
        while index < lines.count, index - startIndex <= maxDisplayMathLines {
            let line = lines[index]
            if let closingRange = line.range(of: closing) {
                let suffix = line[closingRange.upperBound...].trimmingCharacters(in: .whitespaces)
                guard suffix.isEmpty else { return nil }
                parts.append(String(line[..<closingRange.lowerBound]))
                return (parts.joined(separator: "\n"), index - startIndex + 1)
            }
            parts.append(line)
            index += 1
        }

        return nil
    }

    private nonisolated static func mathEnvironmentName(fromBeginLine line: String) -> String? {
        guard line.hasPrefix("\\begin{") else { return nil }
        let start = line.index(line.startIndex, offsetBy: "\\begin{".count)
        guard let end = line[start...].firstIndex(of: "}") else { return nil }
        let environment = String(line[start..<end])
        return mathEnvironmentNames.contains(environment) ? environment : nil
    }

    nonisolated static func readCommand(
        in text: String,
        at index: String.Index
    ) -> (name: String, endIndex: String.Index)? {
        guard index < text.endIndex, text[index] == "\\" else { return nil }
        var cursor = text.index(after: index)
        guard cursor < text.endIndex else { return nil }

        if text[cursor].isLetter {
            let start = cursor
            while cursor < text.endIndex, text[cursor].isLetter {
                cursor = text.index(after: cursor)
            }
            if cursor < text.endIndex, text[cursor] == "*" {
                cursor = text.index(after: cursor)
            }
            return (String(text[start..<cursor]), cursor)
        }

        let name = String(text[cursor])
        cursor = text.index(after: cursor)
        return (name, cursor)
    }

    nonisolated static func parseRequiredGroup(
        in text: String,
        from index: String.Index
    ) -> (content: String, endIndex: String.Index)? {
        var cursor = skipWhitespace(in: text, from: index)
        guard cursor < text.endIndex else { return nil }

        if text[cursor] == "{" {
            return parseBalancedGroup(in: text, at: cursor, open: "{", close: "}")
        }

        let start = cursor
        cursor = text.index(after: cursor)
        return (String(text[start..<cursor]), cursor)
    }

    nonisolated static func parseOptionalGroup(
        in text: String,
        from index: String.Index
    ) -> (content: String, endIndex: String.Index)? {
        let cursor = skipWhitespace(in: text, from: index)
        guard cursor < text.endIndex, text[cursor] == "[" else { return nil }
        return parseBalancedGroup(in: text, at: cursor, open: "[", close: "]")
    }

    nonisolated static func parseOptionalOrRequiredGroup(
        in text: String,
        from index: String.Index
    ) -> (content: String, endIndex: String.Index)? {
        parseOptionalGroup(in: text, from: index) ?? parseRequiredGroup(in: text, from: index)
    }

    private nonisolated static func parseBalancedGroup(
        in text: String,
        at index: String.Index,
        open: Character,
        close: Character
    ) -> (content: String, endIndex: String.Index)? {
        guard index < text.endIndex, text[index] == open else { return nil }
        var depth = 0
        var cursor = index
        let contentStart = text.index(after: index)

        while cursor < text.endIndex {
            let character = text[cursor]
            if character == "\\" {
                let next = text.index(after: cursor)
                cursor = next < text.endIndex ? text.index(after: next) : next
                continue
            }

            if character == open {
                depth += 1
            } else if character == close {
                depth -= 1
                if depth == 0 {
                    return (String(text[contentStart..<cursor]), text.index(after: cursor))
                }
            }

            cursor = text.index(after: cursor)
        }

        return nil
    }

    private nonisolated static func skipWhitespace(in text: String, from index: String.Index) -> String.Index {
        var cursor = index
        while cursor < text.endIndex, text[cursor].isWhitespace {
            cursor = text.index(after: cursor)
        }
        return cursor
    }

    private nonisolated static func closingDollar(
        in text: String,
        from start: String.Index,
        maxCharacters: Int
    ) -> String.Index? {
        var cursor = start
        var scanned = 0
        while cursor < text.endIndex, scanned < maxCharacters {
            if text[cursor] == "$", !isEscapedDollar(in: text, at: cursor) {
                return cursor
            }
            cursor = text.index(after: cursor)
            scanned += 1
        }
        return nil
    }

    private nonisolated static func boundedRange(
        of marker: String,
        in text: String,
        from start: String.Index,
        maxCharacters: Int
    ) -> Range<String.Index>? {
        var cursor = start
        var scanned = 0
        while cursor < text.endIndex, scanned < maxCharacters {
            if text[cursor...].hasPrefix(marker) {
                return cursor..<text.index(cursor, offsetBy: marker.count)
            }
            cursor = text.index(after: cursor)
            scanned += 1
        }
        return nil
    }

    private nonisolated static func isEscapedDollar(in text: String, at index: String.Index) -> Bool {
        guard index > text.startIndex else { return false }
        var cursor = text.index(before: index)
        var backslashCount = 0
        while true {
            if text[cursor] == "\\" {
                backslashCount += 1
            } else {
                break
            }

            if cursor == text.startIndex { break }
            cursor = text.index(before: cursor)
        }
        return backslashCount % 2 == 1
    }

    nonisolated static func nextLaTeXTrigger(in text: String, after index: String.Index) -> String.Index {
        var cursor = index
        while cursor < text.endIndex {
            if text[cursor] == "$" || text[cursor] == "\\" {
                return cursor
            }
            cursor = text.index(after: cursor)
        }
        return text.endIndex
    }

    private nonisolated static func hasPrefix(_ marker: String, in text: String, at index: String.Index) -> Bool {
        text[index...].hasPrefix(marker)
    }
}
