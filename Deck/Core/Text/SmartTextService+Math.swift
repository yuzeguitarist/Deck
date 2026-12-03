// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit

// MARK: - Math Expression Detection & Calculation

extension SmartTextService {
    struct CalculationResult: Sendable {
        let expression: String
        let result: Double
        let formattedResult: String
        let isValid: Bool
    }

    nonisolated func detectAndCalculate(_ text: String) -> CalculationResult? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate: String = {
            if let equal = trimmed.firstIndex(of: "=") {
                return String(trimmed[..<equal]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return trimmed
        }()

        guard candidate.count >= 3 && candidate.count <= 100 else { return nil }

        let lowered = candidate.lowercased()

        let hasDigit = candidate.contains(where: { $0.isNumber })
        let hasOperator = candidate.contains(where: { "+-*/^%".contains($0) }) ||
                          lowered.contains("sqrt") ||
                          lowered.contains("pow")

        guard hasDigit && hasOperator else { return nil }
        guard isLikelyMathExpression(candidate, lowered: lowered) else { return nil }

        if looksLikeCode(candidate) || looksLikePath(candidate) || looksLikeDate(candidate) {
            return nil
        }

        if let result = evaluateExpression(candidate) {
            let formatted = formatNumber(result)
            return CalculationResult(
                expression: candidate,
                result: result,
                formattedResult: formatted,
                isValid: true
            )
        }

        return nil
    }

    private nonisolated static let calcAllowedChars: CharacterSet = CharacterSet(charactersIn: "0123456789.+-*/^%(),=xX ×÷\t\r\n").union(.letters)

    private nonisolated func isLikelyMathExpression(_ text: String, lowered: String) -> Bool {
        guard text.unicodeScalars.allSatisfy({ Self.calcAllowedChars.contains($0) }) else {
            return false
        }

        guard hasBalancedParentheses(text) else {
            return false
        }

        // Allow only sqrt / pow as letter functions, so ordinary text never reaches NSExpression.
        let stripped = lowered
            .replacingOccurrences(of: "sqrt", with: "")
            .replacingOccurrences(of: "pow", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")
            .replacingOccurrences(of: "\n", with: "")
        if stripped.rangeOfCharacter(from: .letters) != nil {
            return false
        }

        return true
    }

    private nonisolated func looksLikeCode(_ text: String) -> Bool {
        let codePatterns = ["func ", "def ", "var ", "let ", "const ", "class ",
                           "if (", "for (", "while (", "return ", "import "]
        return codePatterns.contains { text.contains($0) }
    }

    private nonisolated func looksLikePath(_ text: String) -> Bool {
        text.hasPrefix("/") || text.hasPrefix("~") || text.contains("://")
    }

    private nonisolated func looksLikeDate(_ text: String) -> Bool {
        let datePattern = #"^\d{4}[-/]\d{1,2}[-/]\d{1,2}"#
        if let regex = self.regex(for: datePattern),
           regex.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil {
            return true
        }
        return false
    }

    private nonisolated func evaluateExpression(_ expression: String) -> Double? {
        var expr = expression
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "x", with: "*", options: .caseInsensitive)
            .replacingOccurrences(of: "^", with: "**") // NSExpression uses ** for exponentiation
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")

        // Support equations: evaluate only the left side of "=", e.g. "128*24=3072"
        if let equal = expr.firstIndex(of: "=") {
            expr = String(expr[..<equal])
        }
        guard !expr.isEmpty else { return nil }

        guard let normalizedSqrt = normalizeSqrtFunctions(in: expr) else { return nil }
        expr = normalizedSqrt

        // Percent sign (50% -> 0.5)
        expr = expr.replacingOccurrences(of: "%", with: "*0.01")

        // Safety check: allow only digits, operators and parentheses
        let allowedChars = CharacterSet(charactersIn: "0123456789.+-*/(),")
            .union(CharacterSet(charactersIn: "pow,"))
        guard expr.unicodeScalars.allSatisfy({ allowedChars.contains($0) || $0 == "*" }) else {
            return nil
        }
        guard hasBalancedParentheses(expr) else { return nil }

        let exprSnapshot = expr
        let rawResult: Any?
        do {
            rawResult = try ObjcExceptionCatcher.try({
                let nsExpr = NSExpression(format: exprSnapshot)
                return nsExpr.expressionValue(with: nil, context: nil)
            })
        } catch {
            let errorMessage = error.localizedDescription
            Task { @MainActor in
                log.debug("Invalid math expression: \(exprSnapshot). error: \(errorMessage)")
            }
            return nil
        }

        if let result = rawResult as? NSNumber {
            let doubleResult = result.doubleValue
            guard doubleResult.isFinite else { return nil }
            return doubleResult
        }

        return nil
    }

    private nonisolated func hasBalancedParentheses(_ text: String) -> Bool {
        var depth = 0
        for ch in text {
            if ch == "(" {
                depth += 1
            } else if ch == ")" {
                depth -= 1
                if depth < 0 { return false }
            }
        }
        return depth == 0
    }

    private nonisolated func normalizeSqrtFunctions(in expression: String) -> String? {
        var output = expression
        while let sqrtRange = output.range(of: "sqrt(", options: [.caseInsensitive]) {
            let opening = output.index(before: sqrtRange.upperBound)
            guard let closing = matchingClosingParenthesis(in: output, openingAt: opening) else {
                return nil
            }
            let argumentStart = output.index(after: opening)
            let argument = String(output[argumentStart..<closing])
            let replacement = "pow(\(argument),0.5)"
            output.replaceSubrange(sqrtRange.lowerBound...closing, with: replacement)
        }
        return output
    }

    private nonisolated func matchingClosingParenthesis(in text: String, openingAt opening: String.Index) -> String.Index? {
        guard text[opening] == "(" else { return nil }
        var depth = 0
        var idx = opening
        while idx < text.endIndex {
            let ch = text[idx]
            if ch == "(" {
                depth += 1
            } else if ch == ")" {
                depth -= 1
                if depth == 0 { return idx }
                if depth < 0 { return nil }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    private nonisolated static let numberFormatterThreadKey = "Deck.SmartTextService.NumberFormatter"

    private nonisolated func threadLocalNumberFormatter() -> NumberFormatter {
        if let cached = Thread.current.threadDictionary[Self.numberFormatterThreadKey] as? NumberFormatter {
            return cached
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 10
        formatter.minimumFractionDigits = 0
        Thread.current.threadDictionary[Self.numberFormatterThreadKey] = formatter
        return formatter
    }

    private nonisolated func formatNumber(_ number: Double) -> String {
        if number.rounded(.towardZero) == number,
           number >= Double(Int64.min),
           number <= Double(Int64.max) {
            return String(Int64(number))
        }
        let formatter = threadLocalNumberFormatter()
        return formatter.string(from: NSNumber(value: number)) ?? String(number)
    }
}
