// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum LaTeXPreviewRenderer {
    nonisolated static let defaultMaxLength = 200_000
    nonisolated static let detectionSampleLimit = 48_000
    nonisolated private static let maxInlineMathCharacters = 4_096
    nonisolated private static let maxDisplayMathLines = 80
    nonisolated private static let maxFormulaCharacters = 4_096
    nonisolated private static let triggerCharacters = CharacterSet(charactersIn: "$\\")

    nonisolated(unsafe) private static let formulaCache: NSCache<NSString, NSAttributedString> = {
        let cache = NSCache<NSString, NSAttributedString>()
        cache.countLimit = 512
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()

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

    nonisolated static func renderPlainText(
        _ text: String,
        maxLength: Int = defaultMaxLength
    ) -> NSAttributedString {
        let prepared = preparedContent(text, maxLength: maxLength)
        let output = NSMutableAttributedString()
        let lines = prepared.content.components(separatedBy: "\n")
        var codeFence: MarkdownCodeFence?
        var lineIndex = 0

        while lineIndex < lines.count {
            if Task.isCancelled { break }

            let rawLine = lines[lineIndex]
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if let fence = codeFence {
                let closes = fence.closes(on: trimmed)
                appendPlainLine(rawLine, to: output, isCode: !closes)
                if closes { codeFence = nil }
                lineIndex += 1
                continue
            }

            if let fence = MarkdownCodeFence(opening: trimmed) {
                appendPlainLine(rawLine, to: output)
                codeFence = fence
                lineIndex += 1
                continue
            }

            if let displayMath = parseDisplayMathBlock(lines: lines, startIndex: lineIndex) {
                appendDisplayMath(displayMath.expression, to: output)
                lineIndex += displayMath.sourceLineCount
                continue
            }

            if let standaloneMath = parseStandaloneMathLine(rawLine) {
                appendDisplayMath(standaloneMath, to: output)
                lineIndex += 1
                continue
            }

            appendInlineLine(rawLine, to: output)
            lineIndex += 1
        }

        if prepared.isTruncated {
            appendPlainLine("…", to: output)
        }

        return output
    }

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

    nonisolated static func renderInlineMath(
        _ expression: String,
        baseFont: NSFont,
        color: NSColor
    ) -> NSAttributedString {
        renderFormula(expression, displayMode: false, baseFontSize: baseFont.pointSize, color: color)
    }

    nonisolated static func renderDisplayMath(
        _ expression: String,
        baseFont: NSFont,
        color: NSColor
    ) -> NSAttributedString {
        renderFormula(expression, displayMode: true, baseFontSize: max(baseFont.pointSize + 2, 15), color: color)
    }

    nonisolated static func plainText(for expression: String) -> String {
        // Markdown "copy plain text" should export the formula as the user sees it, not raw TeX.
        // e.g. `\frac{-b \pm \sqrt{...}}{2a}` becomes `(-b ± √(...))⁄(2a)`.
        // Code blocks and inline code never reach this path and keep their raw content.
        let normalized = normalizedFormula(expression)
        guard !normalized.isEmpty else { return "" }
        var index = normalized.startIndex
        var output = String()
        output.reserveCapacity(normalized.count)
        appendPlainMathExpression(normalized, index: &index, stopAt: nil, to: &output)
        return normalizedRenderedPlainFormula(output)
    }

    private nonisolated static func preparedContent(
        _ text: String,
        maxLength: Int
    ) -> (content: String, isTruncated: Bool) {
        var content = normalizeLineEndings(text)
        var isTruncated = false
        if content.utf16.count > maxLength {
            let prefix = content.prefix(maxLength)
            if prefix.endIndex != content.endIndex {
                content = String(prefix)
                isTruncated = true
            }
        }
        return (content, isTruncated)
    }

    private nonisolated static func normalizeLineEndings(_ text: String) -> String {
        guard text.range(of: "\r") != nil else { return text }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private nonisolated static func appendInlineLine(_ line: String, to output: NSMutableAttributedString) {
        let rendered = renderInlineText(
            line,
            baseFont: NSFont.systemFont(ofSize: 13),
            color: NSColor.labelColor
        )
        appendLine(rendered, to: output, paragraphStyle: paragraphStyle(spacingAfter: 2))
    }

    private nonisolated static func appendPlainLine(
        _ line: String,
        to output: NSMutableAttributedString,
        isCode: Bool = false
    ) {
        let font = isCode
            ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            : NSFont.systemFont(ofSize: 13)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor,
            .backgroundColor: isCode ? NSColor.textBackgroundColor.withAlphaComponent(0.45) : NSColor.clear
        ]
        appendLine(NSAttributedString(string: line, attributes: attributes), to: output, paragraphStyle: paragraphStyle(spacingAfter: isCode ? 0 : 2))
    }

    private nonisolated static func appendDisplayMath(_ expression: String, to output: NSMutableAttributedString) {
        let rendered = renderDisplayMath(expression, baseFont: NSFont.systemFont(ofSize: 13), color: NSColor.labelColor)
        appendLine(
            rendered,
            to: output,
            paragraphStyle: paragraphStyle(spacingBefore: 4, spacingAfter: 6, alignment: .center)
        )
    }

    private nonisolated static func renderInlineText(
        _ text: String,
        baseFont: NSFont,
        color: NSColor
    ) -> NSAttributedString {
        guard text.rangeOfCharacter(from: triggerCharacters) != nil else {
            return NSAttributedString(string: text, attributes: [.font: baseFont, .foregroundColor: color])
        }

        let output = NSMutableAttributedString()
        var index = text.startIndex
        while index < text.endIndex {
            if let math = parseInlineMath(in: text, at: index) {
                output.append(renderInlineMath(math.expression, baseFont: baseFont, color: color))
                index = math.endIndex
                continue
            }

            if index == text.startIndex,
               let standaloneMath = parseStandaloneMathLine(text) {
                output.append(renderInlineMath(standaloneMath, baseFont: baseFont, color: color))
                index = text.endIndex
                continue
            }

            if let math = parseBareInlineMathCommand(in: text, at: index) {
                output.append(renderInlineMath(math.expression, baseFont: baseFont, color: color))
                index = math.endIndex
                continue
            }

            let next = nextLaTeXTrigger(in: text, after: index)
            if next > index {
                output.append(NSAttributedString(string: String(text[index..<next]), attributes: [.font: baseFont, .foregroundColor: color]))
                index = next
            } else {
                output.append(NSAttributedString(string: String(text[index]), attributes: [.font: baseFont, .foregroundColor: color]))
                index = text.index(after: index)
            }
        }
        return output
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

    private nonisolated static func renderFormula(
        _ expression: String,
        displayMode: Bool,
        baseFontSize: CGFloat,
        color: NSColor
    ) -> NSAttributedString {
        let normalized = normalizedFormula(expression)
        guard !normalized.isEmpty else {
            return NSAttributedString(string: "")
        }

        let cacheKey = "\(displayMode ? "d" : "i")|\(Int(baseFontSize * 10))|\(normalized)" as NSString
        if let cached = formulaCache.object(forKey: cacheKey) {
            return NSAttributedString(attributedString: cached)
        }

        let font = mathFont(size: baseFontSize, weight: .regular)
        let mutable = NSMutableAttributedString()
        var index = normalized.startIndex
        appendMathExpression(
            normalized,
            index: &index,
            stopAt: nil,
            font: font,
            color: color,
            displayMode: displayMode,
            to: mutable
        )

        if mutable.length == 0 {
            mutable.append(NSAttributedString(string: normalized, attributes: [.font: font, .foregroundColor: color]))
        }

        let cached = NSAttributedString(attributedString: mutable)
        formulaCache.setObject(cached, forKey: cacheKey, cost: max(64, normalized.utf16.count * 4))
        return NSAttributedString(attributedString: cached)
    }

    private nonisolated static func appendMathExpression(
        _ text: String,
        index: inout String.Index,
        stopAt: Character?,
        font: NSFont,
        color: NSColor,
        displayMode: Bool,
        to output: NSMutableAttributedString
    ) {
        while index < text.endIndex {
            if Task.isCancelled { return }
            let character = text[index]

            if let stopAt, character == stopAt {
                return
            }

            switch character {
            case "\\":
                appendCommand(in: text, index: &index, font: font, color: color, displayMode: displayMode, to: output)
            case "^", "_":
                let isSuperscript = character == "^"
                index = text.index(after: index)
                appendScript(in: text, index: &index, isSuperscript: isSuperscript, font: font, color: color, displayMode: displayMode, to: output)
            case "{":
                index = text.index(after: index)
                appendMathExpression(text, index: &index, stopAt: "}", font: font, color: color, displayMode: displayMode, to: output)
                if index < text.endIndex, text[index] == "}" {
                    index = text.index(after: index)
                }
            case "}":
                return
            case "&":
                appendStyled("   ", font: font, color: color, to: output)
                index = text.index(after: index)
            default:
                appendStyled(String(character), font: font, color: color, to: output)
                index = text.index(after: index)
            }
        }
    }

    private nonisolated static func appendCommand(
        in text: String,
        index: inout String.Index,
        font: NSFont,
        color: NSColor,
        displayMode: Bool,
        to output: NSMutableAttributedString
    ) {
        let commandStart = index
        guard let command = readCommand(in: text, at: index) else {
            appendStyled("\\", font: font, color: color, to: output)
            index = text.index(after: index)
            return
        }

        index = command.endIndex
        switch command.name {
        case "\\":
            appendStyled(displayMode ? "\n" : " ", font: font, color: color, to: output)
        case ",", ";", ":", "!", " ":
            appendStyled(mathSpace(for: command.name), font: font, color: color, to: output)
        case "quad":
            appendStyled("  ", font: font, color: color, to: output)
        case "qquad":
            appendStyled("    ", font: font, color: color, to: output)
        case "left", "right", "big", "Big", "bigg", "Bigg":
            break
        case "frac", "dfrac", "tfrac":
            guard let numerator = parseRequiredGroup(in: text, from: index),
                  let denominator = parseRequiredGroup(in: text, from: numerator.endIndex) else {
                appendStyled(String(text[commandStart..<index]), font: font, color: color, to: output)
                return
            }
            index = denominator.endIndex
            appendFraction(numerator.content, denominator.content, font: font, color: color, displayMode: displayMode, to: output)
        case "sqrt":
            let optionalDegree = parseOptionalGroup(in: text, from: index)
            if let optionalDegree {
                index = optionalDegree.endIndex
            }
            guard let body = parseRequiredGroup(in: text, from: index) else {
                appendStyled("√", font: font, color: color, to: output)
                return
            }
            index = body.endIndex
            if let optionalDegree {
                appendScriptText(optionalDegree.content, isSuperscript: true, font: font, color: color, displayMode: displayMode, to: output)
            }
            appendStyled("√", font: font, color: color, to: output)
            appendStyled("(", font: font, color: color, to: output)
            appendMath(optionalDegree == nil ? body.content : body.content, font: font, color: color, displayMode: displayMode, to: output)
            appendStyled(")", font: font, color: color, to: output)
        case "displaystyle", "textstyle", "scriptstyle", "scriptscriptstyle":
            break
        case "text", "textrm", "operatorname":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                appendStyled(body.content, font: NSFont.systemFont(ofSize: font.pointSize), color: color, to: output)
            }
        case "mathrm":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                appendMath(body.content, font: NSFont.systemFont(ofSize: font.pointSize), color: color, displayMode: displayMode, to: output)
            }
        case "mathtt":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                appendStyled(body.content, font: NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular), color: color, to: output)
            }
        case "mathsf":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                appendStyled(body.content, font: NSFont.systemFont(ofSize: font.pointSize), color: color, to: output)
            }
        case "mathbf", "boldsymbol", "bm":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                appendMath(body.content, font: mathFont(size: font.pointSize, weight: .semibold), color: color, displayMode: displayMode, to: output)
            }
        case "mathit", "emph":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                appendStyled(body.content, font: italicMathFont(size: font.pointSize), color: color, to: output)
            }
        case "mathcal", "mathscr":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                appendStyled(styledMathLetters(body.content, style: .script), font: mathFont(size: font.pointSize, weight: .regular), color: color, to: output)
            }
        case "mathbb":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                appendStyled(styledMathLetters(body.content, style: .blackboardBold), font: mathFont(size: font.pointSize, weight: .regular), color: color, to: output)
            }
        case "mathfrak":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                appendStyled(styledMathLetters(body.content, style: .fraktur), font: mathFont(size: font.pointSize, weight: .regular), color: color, to: output)
            }
        case "begin":
            if let environment = parseRequiredGroup(in: text, from: index),
               let rendered = renderEnvironment(environment.content, in: text, from: environment.endIndex, font: font, color: color, displayMode: displayMode) {
                index = rendered.endIndex
                output.append(rendered.attributedText)
            } else {
                appendStyled("\\begin", font: font, color: color, to: output)
            }
        case "binom", "dbinom", "tbinom":
            guard let top = parseRequiredGroup(in: text, from: index),
                  let bottom = parseRequiredGroup(in: text, from: top.endIndex) else {
                appendStyled(String(text[commandStart..<index]), font: font, color: color, to: output)
                return
            }
            index = bottom.endIndex
            appendStyled("(", font: font, color: color, to: output)
            appendFraction(top.content, bottom.content, font: font, color: color, displayMode: displayMode, to: output)
            appendStyled(")", font: font, color: color, to: output)
        case "overline", "underline", "bar", "hat", "tilde", "vec", "dot", "ddot":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                appendAccented(body.content, accentCommand: command.name, font: font, color: color, displayMode: displayMode, to: output)
            }
        case "abs", "norm", "qty", "pqty", "bqty", "vqty", "Bqty":
            if let body = parseOptionalOrRequiredGroup(in: text, from: index) {
                index = body.endIndex
                let delimiters = physicsWrapperDelimiters(for: command.name)
                appendStyled(delimiters.left, font: font, color: color, to: output)
                appendMath(body.content, font: font, color: color, displayMode: displayMode, to: output)
                appendStyled(delimiters.right, font: font, color: color, to: output)
            }
        case "dv", "pdv":
            if let numerator = parseOptionalOrRequiredGroup(in: text, from: index),
               let denominator = parseOptionalOrRequiredGroup(in: text, from: numerator.endIndex) {
                index = denominator.endIndex
                let symbol = command.name == "pdv" ? "∂" : "d"
                appendStyled(symbol, font: font, color: color, to: output)
                appendMath(numerator.content, font: font, color: color, displayMode: displayMode, to: output)
                appendStyled("⁄", font: font, color: color, to: output)
                appendStyled(symbol, font: font, color: color, to: output)
                appendMath(denominator.content, font: font, color: color, displayMode: displayMode, to: output)
            } else {
                appendStyled(command.name == "pdv" ? "∂" : "d", font: font, color: color, to: output)
            }
        case "label", "nonumber", "notag":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
            }
        case "tag":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                appendStyled("(\(body.content))", font: font, color: color, to: output)
            }
        case "limits", "nolimits":
            break
        case "hline", "toprule", "midrule", "bottomrule":
            appendStyled("────────", font: font, color: color, to: output)
        default:
            if let symbol = latexSymbolMap[command.name] {
                appendStyled(symbol, font: font, color: color, to: output)
            } else if mathFunctionNames.contains(command.name) {
                appendStyled(command.name, font: NSFont.systemFont(ofSize: font.pointSize), color: color, to: output)
            } else {
                appendStyled("\\" + command.name, font: font, color: color, to: output)
            }
        }
    }

    private nonisolated static func appendScript(
        in text: String,
        index: inout String.Index,
        isSuperscript: Bool,
        font: NSFont,
        color: NSColor,
        displayMode: Bool,
        to output: NSMutableAttributedString
    ) {
        guard let group = parseRequiredGroup(in: text, from: index) else { return }
        index = group.endIndex
        appendScriptText(group.content, isSuperscript: isSuperscript, font: font, color: color, displayMode: displayMode, to: output)
    }

    private nonisolated static func appendScriptText(
        _ script: String,
        isSuperscript: Bool,
        font: NSFont,
        color: NSColor,
        displayMode: Bool,
        to output: NSMutableAttributedString
    ) {
        let scriptFont = mathFont(size: max(font.pointSize * 0.72, 8), weight: .regular)
        let rendered = NSMutableAttributedString()
        var scriptIndex = script.startIndex
        appendMathExpression(script, index: &scriptIndex, stopAt: nil, font: scriptFont, color: color, displayMode: displayMode, to: rendered)
        rendered.addAttribute(
            .baselineOffset,
            value: isSuperscript ? font.pointSize * 0.38 : -font.pointSize * 0.22,
            range: NSRange(location: 0, length: rendered.length)
        )
        output.append(rendered)
    }

    private nonisolated static func appendFraction(
        _ numerator: String,
        _ denominator: String,
        font: NSFont,
        color: NSColor,
        displayMode: Bool,
        to output: NSMutableAttributedString
    ) {
        if displayMode,
           numerator.utf16.count <= 48,
           denominator.utf16.count <= 48,
           numerator.rangeOfCharacter(from: CharacterSet(charactersIn: "\\_^")) == nil,
           denominator.rangeOfCharacter(from: CharacterSet(charactersIn: "\\_^")) == nil {
            let top = normalizedFormula(numerator)
            let bottom = normalizedFormula(denominator)
            let width = max(displayWidth(top), displayWidth(bottom), 1)
            let line = String(repeating: "─", count: max(3, width))
            let stacked = "\(center(top, width: width))\n\(line)\n\(center(bottom, width: width))"
            appendStyled(stacked, font: mathFont(size: max(font.pointSize - 1, 12), weight: .regular), color: color, to: output)
            return
        }

        appendStyled("(", font: font, color: color, to: output)
        appendMath(numerator, font: font, color: color, displayMode: displayMode, to: output)
        appendStyled(")⁄(", font: font, color: color, to: output)
        appendMath(denominator, font: font, color: color, displayMode: displayMode, to: output)
        appendStyled(")", font: font, color: color, to: output)
    }

    private nonisolated static func appendMath(
        _ expression: String,
        font: NSFont,
        color: NSColor,
        displayMode: Bool,
        to output: NSMutableAttributedString
    ) {
        var nestedIndex = expression.startIndex
        appendMathExpression(expression, index: &nestedIndex, stopAt: nil, font: font, color: color, displayMode: displayMode, to: output)
    }

    private nonisolated static func appendPlainMathExpression(
        _ text: String,
        index: inout String.Index,
        stopAt: Character?,
        to output: inout String
    ) {
        while index < text.endIndex {
            let character = text[index]

            if let stopAt, character == stopAt {
                return
            }

            switch character {
            case "\\":
                appendPlainCommand(in: text, index: &index, to: &output)
            case "^", "_":
                let isSuperscript = character == "^"
                index = text.index(after: index)
                appendPlainScript(in: text, index: &index, isSuperscript: isSuperscript, to: &output)
            case "{":
                index = text.index(after: index)
                appendPlainMathExpression(text, index: &index, stopAt: "}", to: &output)
                if index < text.endIndex, text[index] == "}" {
                    index = text.index(after: index)
                }
            case "}":
                return
            case "&":
                appendPlainSpace(to: &output, minimumCount: 3)
                index = text.index(after: index)
            default:
                if character.isWhitespace {
                    appendPlainSpace(to: &output)
                } else {
                    output.append(character)
                }
                index = text.index(after: index)
            }
        }
    }

    private nonisolated static func appendPlainCommand(
        in text: String,
        index: inout String.Index,
        to output: inout String
    ) {
        guard let command = readCommand(in: text, at: index) else {
            output.append("\\")
            index = text.index(after: index)
            return
        }

        index = command.endIndex
        switch command.name {
        case "\\":
            output.append("\n")
        case ",", ";", ":", "!", " ":
            appendPlainSpace(to: &output)
        case "quad":
            appendPlainSpace(to: &output, minimumCount: 2)
        case "qquad":
            appendPlainSpace(to: &output, minimumCount: 4)
        case "left", "right", "big", "Big", "bigg", "Bigg":
            break
        case "frac", "dfrac", "tfrac":
            guard let numerator = parseRequiredGroup(in: text, from: index),
                  let denominator = parseRequiredGroup(in: text, from: numerator.endIndex) else {
                output.append("\\" + command.name)
                return
            }
            index = denominator.endIndex
            output.append("(")
            output.append(plainMathFragment(numerator.content))
            output.append(")⁄(")
            output.append(plainMathFragment(denominator.content))
            output.append(")")
        case "sqrt":
            let optionalDegree = parseOptionalGroup(in: text, from: index)
            if let optionalDegree {
                index = optionalDegree.endIndex
                output.append(scriptPlainText(optionalDegree.content, isSuperscript: true))
            }
            guard let body = parseRequiredGroup(in: text, from: index) else {
                output.append("√")
                return
            }
            index = body.endIndex
            output.append("√(")
            output.append(plainMathFragment(body.content))
            output.append(")")
        case "binom", "dbinom", "tbinom":
            guard let top = parseRequiredGroup(in: text, from: index),
                  let bottom = parseRequiredGroup(in: text, from: top.endIndex) else {
                output.append("\\" + command.name)
                return
            }
            index = bottom.endIndex
            output.append("((")
            output.append(plainMathFragment(top.content))
            output.append(")⁄(")
            output.append(plainMathFragment(bottom.content))
            output.append("))")
        case "text", "textrm", "operatorname":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                output.append(body.content)
            }
        case "mathrm", "mathbf", "boldsymbol", "bm", "mathit", "mathtt", "mathsf", "emph":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                output.append(plainMathFragment(body.content))
            }
        case "mathcal", "mathscr":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                output.append(styledMathLetters(body.content, style: .script))
            }
        case "mathbb":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                output.append(styledMathLetters(body.content, style: .blackboardBold))
            }
        case "mathfrak":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                output.append(styledMathLetters(body.content, style: .fraktur))
            }
        case "overline", "underline", "bar", "hat", "tilde", "vec", "dot", "ddot":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                output.append(accentedPlainText(plainMathFragment(body.content), accentCommand: command.name))
            }
        case "abs", "norm", "qty", "pqty", "bqty", "vqty", "Bqty":
            if let body = parseOptionalOrRequiredGroup(in: text, from: index) {
                index = body.endIndex
                let delimiters = physicsWrapperDelimiters(for: command.name)
                output.append(delimiters.left)
                output.append(plainMathFragment(body.content))
                output.append(delimiters.right)
            }
        case "dv", "pdv":
            if let numerator = parseOptionalOrRequiredGroup(in: text, from: index),
               let denominator = parseOptionalOrRequiredGroup(in: text, from: numerator.endIndex) {
                index = denominator.endIndex
                let symbol = command.name == "pdv" ? "∂" : "d"
                output.append(symbol)
                output.append(plainMathFragment(numerator.content))
                output.append("⁄")
                output.append(symbol)
                output.append(plainMathFragment(denominator.content))
            } else {
                output.append(command.name == "pdv" ? "∂" : "d")
            }
        case "begin":
            if let environment = parseRequiredGroup(in: text, from: index),
               let rendered = renderPlainEnvironment(environment.content, in: text, from: environment.endIndex) {
                index = rendered.endIndex
                output.append(rendered.text)
            } else {
                output.append("\\begin")
            }
        case "label", "nonumber", "notag":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
            }
        case "tag":
            if let body = parseRequiredGroup(in: text, from: index) {
                index = body.endIndex
                output.append("(\(body.content))")
            }
        case "limits", "nolimits", "displaystyle", "textstyle", "scriptstyle", "scriptscriptstyle":
            break
        case "hline", "toprule", "midrule", "bottomrule":
            output.append("────────")
        default:
            if let symbol = latexSymbolMap[command.name] {
                output.append(symbol)
            } else if mathFunctionNames.contains(command.name) {
                output.append(command.name)
            } else {
                output.append("\\" + command.name)
            }
        }
    }

    private nonisolated static func appendPlainScript(
        in text: String,
        index: inout String.Index,
        isSuperscript: Bool,
        to output: inout String
    ) {
        guard let group = parseRequiredGroup(in: text, from: index) else { return }
        index = group.endIndex
        output.append(scriptPlainText(group.content, isSuperscript: isSuperscript))
    }

    private nonisolated static func plainMathFragment(_ expression: String) -> String {
        var index = expression.startIndex
        var output = String()
        output.reserveCapacity(expression.count)
        appendPlainMathExpression(expression, index: &index, stopAt: nil, to: &output)
        return normalizedRenderedPlainFormula(output)
    }

    private nonisolated static func scriptPlainText(_ expression: String, isSuperscript: Bool) -> String {
        let plain = plainMathFragment(expression)
        guard !plain.isEmpty else { return "" }
        let map = isSuperscript ? superscriptCharacterMap : subscriptCharacterMap
        var mapped = String()
        mapped.reserveCapacity(plain.count)
        for character in plain {
            guard let replacement = map[character] else {
                return isSuperscript ? "^(\(plain))" : "_(\(plain))"
            }
            mapped.append(replacement)
        }
        return mapped
    }

    private nonisolated static func appendPlainSpace(to output: inout String, minimumCount: Int = 1) {
        if output.last == "\n" {
            return
        }
        let trailingSpaces = output.reversed().prefix { $0 == " " }.count
        if trailingSpaces >= minimumCount {
            return
        }
        output.append(String(repeating: " ", count: minimumCount - trailingSpaces))
    }

    private nonisolated static func accentedPlainText(_ text: String, accentCommand: String) -> String {
        let mark: String
        switch accentCommand {
        case "overline", "bar":
            mark = "\u{0305}"
        case "underline":
            mark = "\u{0332}"
        case "hat":
            mark = "\u{0302}"
        case "tilde":
            mark = "\u{0303}"
        case "vec":
            mark = "\u{20D7}"
        case "dot":
            mark = "\u{0307}"
        case "ddot":
            mark = "\u{0308}"
        default:
            mark = ""
        }
        guard !mark.isEmpty else { return text }
        return text.map { String($0) + mark }.joined()
    }

    private nonisolated static func appendAccented(
        _ expression: String,
        accentCommand: String,
        font: NSFont,
        color: NSColor,
        displayMode: Bool,
        to output: NSMutableAttributedString
    ) {
        let rendered = NSMutableAttributedString()
        appendMath(expression, font: font, color: color, displayMode: displayMode, to: rendered)
        let mark: String
        switch accentCommand {
        case "overline", "bar":
            mark = "\u{0305}"
        case "underline":
            mark = "\u{0332}"
        case "hat":
            mark = "\u{0302}"
        case "tilde":
            mark = "\u{0303}"
        case "vec":
            mark = "\u{20D7}"
        case "dot":
            mark = "\u{0307}"
        case "ddot":
            mark = "\u{0308}"
        default:
            mark = ""
        }

        if rendered.length == 0 || mark.isEmpty {
            output.append(rendered)
            return
        }

        // Lightweight rendering: prefer combining marks to keep cache and scroll cost very low.
        let accented = NSMutableAttributedString()
        for character in rendered.string {
            accented.append(NSAttributedString(string: String(character) + mark, attributes: [.font: font, .foregroundColor: color]))
        }
        output.append(accented)
    }

    private nonisolated static func appendStyled(
        _ text: String,
        font: NSFont,
        color: NSColor,
        to output: NSMutableAttributedString
    ) {
        guard !text.isEmpty else { return }
        output.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
    }

    private nonisolated static func appendLine(
        _ line: NSAttributedString,
        to output: NSMutableAttributedString,
        paragraphStyle: NSParagraphStyle
    ) {
        let mutable = NSMutableAttributedString(attributedString: line)
        if mutable.length > 0 {
            mutable.addAttribute(.paragraphStyle, value: paragraphStyle, range: NSRange(location: 0, length: mutable.length))
        }
        output.append(mutable)
        output.append(NSAttributedString(string: "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle
        ]))
    }

    private nonisolated static func paragraphStyle(
        spacingBefore: CGFloat = 0,
        spacingAfter: CGFloat = 0,
        alignment: NSTextAlignment = .natural
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.lineSpacing = 1.5
        style.paragraphSpacingBefore = spacingBefore
        style.paragraphSpacing = spacingAfter
        style.alignment = alignment
        return style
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

    private nonisolated static func renderEnvironment(
        _ environment: String,
        in text: String,
        from start: String.Index,
        font: NSFont,
        color: NSColor,
        displayMode: Bool
    ) -> (attributedText: NSAttributedString, endIndex: String.Index)? {
        let closing = "\\end{\(environment)}"
        guard let closingRange = text.range(of: closing, range: start..<text.endIndex) else { return nil }
        let body = String(text[start..<closingRange.lowerBound])
        let renderedText = renderEnvironmentBody(environment, body: body, font: font, color: color, displayMode: displayMode)
        return (
            renderedText,
            closingRange.upperBound
        )
    }

    private nonisolated static func renderEnvironmentBody(
        _ environment: String,
        body: String,
        font: NSFont,
        color: NSColor,
        displayMode: Bool
    ) -> NSAttributedString {
        let rowSeparator = "\\\\"
        let rows = body.components(separatedBy: rowSeparator)
        let renderedRows = rows
            .map { row in
                row.components(separatedBy: "&")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
            .filter { cells in
                cells.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }

        guard !renderedRows.isEmpty else {
            return renderFormula(body, displayMode: displayMode, baseFontSize: font.pointSize, color: color)
        }

        let output = NSMutableAttributedString()
        let delimiters = matrixDelimiters(for: environment)
        if let left = delimiters.left {
            appendStyled(left, font: font, color: color, to: output)
            appendStyled("\n", font: font, color: color, to: output)
        }

        for rowIndex in renderedRows.indices {
            let cells = renderedRows[rowIndex]
            if environment == "cases", rowIndex == renderedRows.startIndex {
                appendStyled("{ ", font: font, color: color, to: output)
            } else if environment == "cases" {
                appendStyled("  ", font: font, color: color, to: output)
            }

            for cellIndex in cells.indices {
                if cellIndex > cells.startIndex {
                    appendStyled("   ", font: font, color: color, to: output)
                }
                appendMath(cells[cellIndex], font: font, color: color, displayMode: displayMode, to: output)
            }

            if rowIndex < renderedRows.index(before: renderedRows.endIndex) || delimiters.right != nil {
                appendStyled("\n", font: font, color: color, to: output)
            }
        }

        if let right = delimiters.right {
            appendStyled(right, font: font, color: color, to: output)
        }

        return output
    }

    private nonisolated static func matrixDelimiters(for environment: String) -> (left: String?, right: String?) {
        switch environment {
        case "pmatrix":
            return ("(", ")")
        case "bmatrix":
            return ("[", "]")
        case "vmatrix":
            return ("|", "|")
        case "Vmatrix":
            return ("‖", "‖")
        case "cases":
            return (nil, nil)
        default:
            return (nil, nil)
        }
    }

    private nonisolated static func physicsWrapperDelimiters(for command: String) -> (left: String, right: String) {
        switch command {
        case "norm":
            return ("‖", "‖")
        case "pqty":
            return ("(", ")")
        case "bqty":
            return ("[", "]")
        case "vqty", "abs":
            return ("|", "|")
        case "Bqty":
            return ("{", "}")
        default:
            return ("(", ")")
        }
    }

    private nonisolated static func renderPlainEnvironment(
        _ environment: String,
        in text: String,
        from start: String.Index
    ) -> (text: String, endIndex: String.Index)? {
        let closing = "\\end{\(environment)}"
        guard let closingRange = text.range(of: closing, range: start..<text.endIndex) else { return nil }
        let body = String(text[start..<closingRange.lowerBound])
        return (
            renderPlainEnvironmentBody(environment, body: body),
            closingRange.upperBound
        )
    }

    private nonisolated static func renderPlainEnvironmentBody(_ environment: String, body: String) -> String {
        let rowSeparator = "\\\\"
        let rows = body.components(separatedBy: rowSeparator)
        let renderedRows = rows
            .map { row in
                row.components(separatedBy: "&")
                    .map { plainMathFragment($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
            .filter { cells in
                cells.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }

        guard !renderedRows.isEmpty else {
            return plainMathFragment(body)
        }

        let delimiters = matrixDelimiters(for: environment)
        var output = String()
        if let left = delimiters.left {
            output.append(left)
            output.append("\n")
        }

        for rowIndex in renderedRows.indices {
            let cells = renderedRows[rowIndex]
            if environment == "cases", rowIndex == renderedRows.startIndex {
                output.append("{ ")
            } else if environment == "cases" {
                output.append("  ")
            }

            output.append(cells.joined(separator: "   "))
            if rowIndex < renderedRows.index(before: renderedRows.endIndex) || delimiters.right != nil {
                output.append("\n")
            }
        }

        if let right = delimiters.right {
            output.append(right)
        }

        return normalizedRenderedPlainFormula(output)
    }

    private enum MathLetterStyle {
        case script
        case blackboardBold
        case fraktur
    }

    private nonisolated static func styledMathLetters(_ text: String, style: MathLetterStyle) -> String {
        let map: [Character: String]
        switch style {
        case .script:
            map = scriptLetterMap
        case .blackboardBold:
            map = blackboardBoldLetterMap
        case .fraktur:
            map = frakturLetterMap
        }

        var output = String()
        output.reserveCapacity(text.count)
        for character in text {
            output.append(map[character] ?? String(character))
        }
        return output
    }

    private nonisolated static func mathEnvironmentName(fromBeginLine line: String) -> String? {
        guard line.hasPrefix("\\begin{") else { return nil }
        let start = line.index(line.startIndex, offsetBy: "\\begin{".count)
        guard let end = line[start...].firstIndex(of: "}") else { return nil }
        let environment = String(line[start..<end])
        return mathEnvironmentNames.contains(environment) ? environment : nil
    }

    private nonisolated static func readCommand(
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

    private nonisolated static func parseRequiredGroup(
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

    private nonisolated static func parseOptionalGroup(
        in text: String,
        from index: String.Index
    ) -> (content: String, endIndex: String.Index)? {
        let cursor = skipWhitespace(in: text, from: index)
        guard cursor < text.endIndex, text[cursor] == "[" else { return nil }
        return parseBalancedGroup(in: text, at: cursor, open: "[", close: "]")
    }

    private nonisolated static func parseOptionalOrRequiredGroup(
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

    private nonisolated static func nextLaTeXTrigger(in text: String, after index: String.Index) -> String.Index {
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

    private nonisolated static func looksLikeMathExpression(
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

    private nonisolated static func countLatexCommands(in text: String) -> Int {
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

    private nonisolated static func strippedLatexCommands(from text: String) -> String {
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

    private nonisolated static func looksLikeProse(_ text: String) -> Bool {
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

    private nonisolated static func isMathCommandName(_ name: String) -> Bool {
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

    private nonisolated static func normalizedFormula(_ expression: String) -> String {
        var normalized = normalizeLineEndings(expression)
            .replacingOccurrences(of: "\\displaystyle", with: "")
            .replacingOccurrences(of: "\\textstyle", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.utf16.count > maxFormulaCharacters {
            normalized = String(normalized.prefix(maxFormulaCharacters)) + "…"
        }
        return normalized
    }

    private nonisolated static func normalizedRenderedPlainFormula(_ text: String) -> String {
        normalizeLineEndings(text)
            .replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func mathFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        NSFont(name: "STIXTwoMath-Regular", size: size)
            ?? NSFont(name: "STIXGeneral-Regular", size: size)
            ?? NSFont(name: "Times New Roman", size: size)
            ?? NSFont.systemFont(ofSize: size, weight: weight)
    }

    private nonisolated static func italicMathFont(size: CGFloat) -> NSFont {
        NSFontManager.shared.convert(mathFont(size: size, weight: .regular), toHaveTrait: .italicFontMask)
    }

    private nonisolated static func mathSpace(for command: String) -> String {
        switch command {
        case "!":
            return ""
        case ",", ":":
            return " "
        case ";":
            return "  "
        default:
            return " "
        }
    }

    private nonisolated static func displayWidth(_ text: String) -> Int {
        text.reduce(0) { partialResult, character in
            partialResult + (character.unicodeScalars.first.map { $0.value >= 0x2E80 ? 2 : 1 } ?? 1)
        }
    }

    private nonisolated static func center(_ text: String, width: Int) -> String {
        let padding = max(0, width - displayWidth(text))
        let left = padding / 2
        return String(repeating: " ", count: left) + text + String(repeating: " ", count: padding - left)
    }

    nonisolated private static let latexSymbolMap: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε",
        "varepsilon": "ϵ", "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ",
        "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν",
        "xi": "ξ", "pi": "π", "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ",
        "sigma": "σ", "varsigma": "ς", "tau": "τ", "upsilon": "υ", "phi": "φ",
        "varphi": "ϕ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ",
        "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "sum": "∑", "prod": "∏", "coprod": "∐", "int": "∫", "iint": "∬", "iiint": "∭",
        "oint": "∮", "partial": "∂", "nabla": "∇", "infty": "∞", "pm": "±", "mp": "∓",
        "times": "×", "div": "÷", "cdot": "·", "ast": "∗", "star": "⋆", "circ": "∘",
        "bullet": "•", "le": "≤", "leq": "≤", "ge": "≥", "geq": "≥", "neq": "≠",
        "approx": "≈", "sim": "∼", "simeq": "≃", "equiv": "≡", "propto": "∝",
        "in": "∈", "notin": "∉", "subset": "⊂", "subseteq": "⊆", "supset": "⊃",
        "supseteq": "⊇", "cup": "∪", "cap": "∩", "emptyset": "∅", "forall": "∀",
        "exists": "∃", "neg": "¬", "land": "∧", "lor": "∨", "to": "→", "rightarrow": "→",
        "leftarrow": "←", "leftrightarrow": "↔", "Rightarrow": "⇒", "Leftarrow": "⇐",
        "Leftrightarrow": "⇔", "mapsto": "↦", "cdots": "⋯", "ldots": "…", "vdots": "⋮",
        "ddots": "⋱", "angle": "∠", "degree": "°", "prime": "′",
        "lt": "<", "gt": ">", "ll": "≪", "gg": "≫", "leqslant": "≤", "geqslant": "≥",
        "prec": "≺", "succ": "≻", "preceq": "≼", "succeq": "≽", "cong": "≅",
        "perp": "⊥", "parallel": "∥", "mid": "∣", "nmid": "∤", "setminus": "∖",
        "oplus": "⊕", "ominus": "⊖", "otimes": "⊗", "oslash": "⊘", "odot": "⊙",
        "wedge": "∧", "vee": "∨", "therefore": "∴", "because": "∵", "ell": "ℓ",
        "Re": "ℜ", "Im": "ℑ", "aleph": "ℵ", "hbar": "ℏ", "dots": "…"
    ]

    nonisolated private static let scriptLetterMap: [Character: String] = [
        "A": "𝒜", "B": "ℬ", "C": "𝒞", "D": "𝒟", "E": "ℰ", "F": "ℱ",
        "G": "𝒢", "H": "ℋ", "I": "ℐ", "J": "𝒥", "K": "𝒦", "L": "ℒ",
        "M": "ℳ", "N": "𝒩", "O": "𝒪", "P": "𝒫", "Q": "𝒬", "R": "ℛ",
        "S": "𝒮", "T": "𝒯", "U": "𝒰", "V": "𝒱", "W": "𝒲", "X": "𝒳",
        "Y": "𝒴", "Z": "𝒵"
    ]

    nonisolated private static let blackboardBoldLetterMap: [Character: String] = [
        "A": "𝔸", "B": "𝔹", "C": "ℂ", "D": "𝔻", "E": "𝔼", "F": "𝔽",
        "G": "𝔾", "H": "ℍ", "I": "𝕀", "J": "𝕁", "K": "𝕂", "L": "𝕃",
        "M": "𝕄", "N": "ℕ", "O": "𝕆", "P": "ℙ", "Q": "ℚ", "R": "ℝ",
        "S": "𝕊", "T": "𝕋", "U": "𝕌", "V": "𝕍", "W": "𝕎", "X": "𝕏",
        "Y": "𝕐", "Z": "ℤ"
    ]

    nonisolated private static let frakturLetterMap: [Character: String] = [
        "A": "𝔄", "B": "𝔅", "C": "ℭ", "D": "𝔇", "E": "𝔈", "F": "𝔉",
        "G": "𝔊", "H": "ℌ", "I": "ℑ", "J": "𝔍", "K": "𝔎", "L": "𝔏",
        "M": "𝔐", "N": "𝔑", "O": "𝔒", "P": "𝔓", "Q": "𝔔", "R": "ℜ",
        "S": "𝔖", "T": "𝔗", "U": "𝔘", "V": "𝔙", "W": "𝔚", "X": "𝔛",
        "Y": "𝔜", "Z": "ℨ"
    ]

    nonisolated private static let superscriptCharacterMap: [Character: String] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
        "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾",
        "a": "ᵃ", "b": "ᵇ", "c": "ᶜ", "d": "ᵈ", "e": "ᵉ",
        "f": "ᶠ", "g": "ᵍ", "h": "ʰ", "i": "ⁱ", "j": "ʲ",
        "k": "ᵏ", "l": "ˡ", "m": "ᵐ", "n": "ⁿ", "o": "ᵒ",
        "p": "ᵖ", "r": "ʳ", "s": "ˢ", "t": "ᵗ", "u": "ᵘ",
        "v": "ᵛ", "w": "ʷ", "x": "ˣ", "y": "ʸ", "z": "ᶻ",
        "A": "ᴬ", "B": "ᴮ", "D": "ᴰ", "E": "ᴱ", "G": "ᴳ",
        "H": "ᴴ", "I": "ᴵ", "J": "ᴶ", "K": "ᴷ", "L": "ᴸ",
        "M": "ᴹ", "N": "ᴺ", "O": "ᴼ", "P": "ᴾ", "R": "ᴿ",
        "T": "ᵀ", "U": "ᵁ", "V": "ⱽ", "W": "ᵂ"
    ]

    nonisolated private static let subscriptCharacterMap: [Character: String] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
        "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎",
        "a": "ₐ", "e": "ₑ", "h": "ₕ", "i": "ᵢ", "j": "ⱼ",
        "k": "ₖ", "l": "ₗ", "m": "ₘ", "n": "ₙ", "o": "ₒ",
        "p": "ₚ", "r": "ᵣ", "s": "ₛ", "t": "ₜ", "u": "ᵤ",
        "v": "ᵥ", "x": "ₓ"
    ]

    nonisolated private static let mathFunctionNames: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan",
        "sinh", "cosh", "tanh", "log", "ln", "lg", "lim", "limsup", "liminf",
        "min", "max", "sup", "inf", "det", "dim", "ker", "arg", "gcd", "Pr", "exp"
    ]

    nonisolated private static let mathWrapperCommandNames: Set<String> = [
        "mathcal", "mathscr", "mathbb", "mathfrak", "mathbf", "boldsymbol", "bm",
        "mathrm", "mathit", "mathtt", "mathsf", "operatorname", "text", "textrm", "emph",
        "displaystyle", "textstyle", "scriptstyle", "scriptscriptstyle"
    ]

    nonisolated private static let accentCommandNames: Set<String> = [
        "overline", "underline", "bar", "hat", "tilde", "vec", "dot", "ddot"
    ]

    nonisolated private static let physicsCommandNames: Set<String> = [
        "abs", "norm", "qty", "pqty", "bqty", "vqty", "Bqty", "dv", "pdv"
    ]

    nonisolated private static let mathEnvironmentNames: Set<String> = [
        "equation", "equation*", "align", "align*", "gather", "gather*", "multline",
        "multline*", "matrix", "pmatrix", "bmatrix", "vmatrix", "Vmatrix", "cases",
        "split", "aligned", "alignedat"
    ]
}
