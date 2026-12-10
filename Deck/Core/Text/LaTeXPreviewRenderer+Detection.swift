// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension LaTeXPreviewRenderer {
    nonisolated static func containsLaTeX(
        _ text: String,
        sampleLimit: Int = detectionSampleLimit
    ) -> Bool {
        guard text.rangeOfCharacter(from: triggerCharacters) != nil else { return false }
        let sample = text.utf16.count > sampleLimit ? String(text.prefix(sampleLimit)) : text
        let lines = sample.components(separatedBy: "\n")
        var codeFence: MarkdownCodeFence?
        var lineIndex = 0

        while lineIndex < lines.count {
            let rawLine = lines[lineIndex]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if let fence = codeFence {
                if fence.closes(on: trimmed) { codeFence = nil }
                lineIndex += 1
                continue
            }

            if let fence = MarkdownCodeFence(opening: trimmed) {
                codeFence = fence
                lineIndex += 1
                continue
            }

            if parseDisplayMathBlock(lines: lines, startIndex: lineIndex) != nil {
                return true
            }

            if parseStandaloneMathLine(rawLine) != nil {
                return true
            }

            if containsInlineMath(in: rawLine) {
                return true
            }

            lineIndex += 1
        }

        return false
    }

    /// Treats TeX/LaTeX source misclassified as `.code` as a LaTeX formula preview.
    /// Requires renderable formula evidence and must not look like real source code, so the "code blocks are not rendered" rule still holds.
    nonisolated static func shouldPreferLaTeXPreview(
        overCodeDetectionFor text: String,
        sampleLimit: Int = detectionSampleLimit
    ) -> Bool {
        guard text.rangeOfCharacter(from: triggerCharacters) != nil else { return false }
        let sample = text.utf16.count > sampleLimit ? String(text.prefix(sampleLimit)) : text
        let lines = sample.components(separatedBy: "\n")

        var codeFence: MarkdownCodeFence?
        var lineIndex = 0
        var displayMathBlocks = 0
        var standaloneMathLines = 0
        var inlineMathLines = 0
        var latexDirectiveLines = 0
        var programmingLines = 0

        while lineIndex < lines.count {
            let rawLine = lines[lineIndex]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if let fence = codeFence {
                if fence.closes(on: trimmed) { codeFence = nil }
                lineIndex += 1
                continue
            }

            if let fence = MarkdownCodeFence(opening: trimmed) {
                codeFence = fence
                lineIndex += 1
                continue
            }

            if let displayMath = parseDisplayMathBlock(lines: lines, startIndex: lineIndex) {
                displayMathBlocks += 1
                lineIndex += max(1, displayMath.sourceLineCount)
                continue
            }

            if parseStandaloneMathLine(rawLine) != nil {
                standaloneMathLines += 1
            } else if containsInlineMath(in: rawLine) {
                inlineMathLines += 1
            }

            if isLaTeXDirectiveLine(trimmed) {
                latexDirectiveLines += 1
            }

            if looksLikeProgrammingLine(trimmed) {
                programmingLines += 1
            }

            lineIndex += 1
        }

        let mathEvidence = displayMathBlocks + standaloneMathLines + inlineMathLines
        guard mathEvidence > 0 else { return false }

        if programmingLines == 0 {
            return true
        }

        // TeX documents usually have several \usepackage / \documentclass declarations; real code that merely
        // contains formula strings rarely has both multiple LaTeX commands and multiple formula blocks.
        if latexDirectiveLines >= 2, displayMathBlocks + standaloneMathLines >= 1, programmingLines <= 1 {
            return true
        }

        return false
    }

    private nonisolated static func containsInlineMath(in text: String) -> Bool {
        guard text.rangeOfCharacter(from: triggerCharacters) != nil else { return false }
        var index = text.startIndex
        var inBacktickCode = false

        while index < text.endIndex {
            if text[index] == "`" {
                inBacktickCode.toggle()
                index = text.index(after: index)
                continue
            }

            if !inBacktickCode, let math = parseInlineMath(in: text, at: index) {
                return !math.expression.isEmpty
            }

            if !inBacktickCode,
               index == text.startIndex,
               parseStandaloneMathLine(text) != nil {
                return true
            }

            if !inBacktickCode,
               parseBareInlineMathCommand(in: text, at: index) != nil {
                return true
            }

            index = text.index(after: index)
        }

        return false
    }

    nonisolated static func looksLikeMathExpression(
        _ expression: String,
        acceptsSingleIdentifier: Bool
    ) -> Bool {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf16.count <= maxFormulaCharacters else { return false }
        if trimmed.range(of: "\n") != nil { return true }
        if trimmed.range(of: #"\\[A-Za-z]+|\^|_|=|≤|≥|≠|\\frac|\\sqrt|\\sum|\\int"#, options: .regularExpression) != nil {
            return true
        }
        if trimmed.rangeOfCharacter(from: CharacterSet(charactersIn: "+-*/<>|→←∞∑∫√")) != nil {
            return true
        }
        if acceptsSingleIdentifier,
           trimmed.rangeOfCharacter(from: .letters) != nil,
           trimmed.rangeOfCharacter(from: .decimalDigits) == nil,
           trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil {
            return true
        }
        return false
    }

    nonisolated static func countLatexCommands(in text: String) -> Int {
        var count = 0
        var cursor = text.startIndex
        while cursor < text.endIndex {
            if text[cursor] == "\\",
               let command = readCommand(in: text, at: cursor),
               isMathCommandName(command.name) {
                count += 1
                cursor = command.endIndex
                continue
            }
            cursor = text.index(after: cursor)
        }
        return count
    }

    nonisolated static func strippedLatexCommands(from text: String) -> String {
        var output = String()
        output.reserveCapacity(text.count)
        var cursor = text.startIndex
        while cursor < text.endIndex {
            if text[cursor] == "\\",
               let command = readCommand(in: text, at: cursor) {
                cursor = command.endIndex
                continue
            }
            output.append(text[cursor])
            cursor = text.index(after: cursor)
        }
        return output
    }

    nonisolated static func looksLikeProse(_ text: String) -> Bool {
        let cleaned = text
            .replacingOccurrences(of: #"[\{\}\[\]\(\)\^_=+\-*/.,:;0-9]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }

        let words = cleaned.split(whereSeparator: \.isWhitespace)
        guard words.count >= 2 else { return false }

        let longWords = words.filter { $0.count >= 3 }.count
        return longWords >= 2
    }

    private nonisolated static func isLaTeXDirectiveLine(_ line: String) -> Bool {
        guard line.hasPrefix("\\") else { return false }
        let directivePrefixes = [
            "\\documentclass", "\\usepackage", "\\newcommand", "\\renewcommand",
            "\\DeclareMathOperator", "\\DeclarePairedDelimiter", "\\DeclareRobustCommand",
            "\\title", "\\author", "\\date", "\\maketitle",
            "\\begin{document}", "\\end{document}"
        ]
        return directivePrefixes.contains { line.hasPrefix($0) }
    }

    private nonisolated static func looksLikeProgrammingLine(_ line: String) -> Bool {
        guard !line.isEmpty else { return false }
        let lower = line.lowercased()
        if isLaTeXDirectiveLine(line) || lower.hasPrefix("\\begin{") || lower.hasPrefix("\\end{") {
            return false
        }

        let prefixes = [
            "import ", "from ", "def ", "class ", "func ", "let ", "var ", "const ",
            "public ", "private ", "protected ", "using ", "#include", "package ",
            "function ", "export ", "return ", "if ", "for ", "while ", "switch "
        ]
        if prefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }

        if lower.contains("=>") || lower.contains("->") || lower.contains("console.") || lower.contains("std::") {
            return true
        }

        if line.hasSuffix(";"), !line.hasPrefix("\\") {
            return true
        }

        return false
    }

    nonisolated static func isMathCommandName(_ name: String) -> Bool {
        latexSymbolMap[name] != nil ||
            mathFunctionNames.contains(name) ||
            mathWrapperCommandNames.contains(name) ||
            name == "frac" ||
            name == "dfrac" ||
            name == "tfrac" ||
            name == "sqrt" ||
            name == "binom" ||
            name == "dbinom" ||
            name == "tbinom" ||
            accentCommandNames.contains(name) ||
            physicsCommandNames.contains(name) ||
            name == "begin" ||
            name == "\\" ||
            name == "," ||
            name == ";" ||
            name == ":" ||
            name == "!" ||
            name == "quad" ||
            name == "qquad" ||
            name == "limits" ||
            name == "nolimits" ||
            name == "tag" ||
            name == "label" ||
            name == "nonumber" ||
            name == "notag" ||
            name == "hline" ||
            name == "toprule" ||
            name == "midrule" ||
            name == "bottomrule"
    }
}
