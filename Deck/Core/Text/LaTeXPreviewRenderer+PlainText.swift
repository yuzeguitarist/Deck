// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension LaTeXPreviewRenderer {
    nonisolated static func appendPlainMathExpression(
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

    nonisolated static func normalizedRenderedPlainFormula(_ text: String) -> String {
        normalizeLineEndings(text)
            .replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
