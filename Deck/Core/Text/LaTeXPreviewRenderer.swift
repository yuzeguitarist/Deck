// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
#if canImport(AppKit)
import AppKit
#endif

enum LaTeXPreviewRenderer {
    nonisolated static let defaultMaxLength = 200_000
    nonisolated static let detectionSampleLimit = 48_000
    nonisolated static let maxInlineMathCharacters = 4_096
    nonisolated static let maxDisplayMathLines = 80
    nonisolated static let maxFormulaCharacters = 4_096
    nonisolated static let triggerCharacters = CharacterSet(charactersIn: "$\\")

#if canImport(AppKit)
    nonisolated(unsafe) private static let formulaCache: NSCache<NSString, NSAttributedString> = {
        let cache = NSCache<NSString, NSAttributedString>()
        cache.countLimit = 512
        cache.totalCostLimit = 2 * 1024 * 1024
        return cache
    }()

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
#endif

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

    nonisolated static func normalizeLineEndings(_ text: String) -> String {
        guard text.range(of: "\r") != nil else { return text }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

#if canImport(AppKit)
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
#endif

    nonisolated static func matrixDelimiters(for environment: String) -> (left: String?, right: String?) {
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

    nonisolated static func physicsWrapperDelimiters(for command: String) -> (left: String, right: String) {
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

#if canImport(AppKit)
    private nonisolated static func mathFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        NSFont(name: "STIXTwoMath-Regular", size: size)
            ?? NSFont(name: "STIXGeneral-Regular", size: size)
            ?? NSFont(name: "Times New Roman", size: size)
            ?? NSFont.systemFont(ofSize: size, weight: weight)
    }

    private nonisolated static func italicMathFont(size: CGFloat) -> NSFont {
        NSFontManager.shared.convert(mathFont(size: size, weight: .regular), toHaveTrait: .italicFontMask)
    }
#endif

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

    nonisolated static let accentCommandNames: Set<String> = [
        "overline", "underline", "bar", "hat", "tilde", "vec", "dot", "ddot"
    ]

    nonisolated static let physicsCommandNames: Set<String> = [
        "abs", "norm", "qty", "pqty", "bqty", "vqty", "Bqty", "dv", "pdv"
    ]

    nonisolated static let mathEnvironmentNames: Set<String> = [
        "equation", "equation*", "align", "align*", "gather", "gather*", "multline",
        "multline*", "matrix", "pmatrix", "bmatrix", "vmatrix", "Vmatrix", "cases",
        "split", "aligned", "alignedat"
    ]
}
