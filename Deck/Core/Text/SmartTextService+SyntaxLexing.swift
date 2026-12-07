// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit

extension SmartTextService {
    nonisolated static let booleanWords: Set<String> = ["true", "false", "yes", "no", "on", "off"]
    nonisolated static let variableSpecialWords: Set<String> = ["self", "super", "this", "cls"]

    nonisolated static func startsWith(_ needle: [UInt16], in haystack: [UInt16], at index: Int) -> Bool {
        guard index >= 0, index + needle.count <= haystack.count else { return false }
        for offset in 0..<needle.count where haystack[index + offset] != needle[offset] {
            return false
        }
        return true
    }

    nonisolated static func scanUntil(_ needle: [UInt16], in units: [UInt16], from start: Int) -> Int {
        guard !needle.isEmpty else { return start }
        var index = max(0, start)
        while index + needle.count <= units.count {
            if startsWith(needle, in: units, at: index) {
                return index + needle.count
            }
            index += 1
        }
        return units.count
    }

    nonisolated static func scanNestedBlockComment(in units: [UInt16], from start: Int) -> Int {
        var index = start
        var depth = 1
        while index + 1 < units.count {
            if units[index] == 47, units[index + 1] == 42 {
                depth += 1
                index += 2
            } else if units[index] == 42, units[index + 1] == 47 {
                depth -= 1
                index += 2
                if depth == 0 { return index }
            } else {
                index += 1
            }
        }
        return units.count
    }

    nonisolated static func scanToLineEnd(in units: [UInt16], from start: Int) -> Int {
        var index = max(0, start)
        while index < units.count, !isNewline(units[index]) {
            index += 1
        }
        return index
    }

    nonisolated static func scanNumber(in units: [UInt16], from start: Int) -> Int {
        var index = start
        if startsWith([48, 120], in: units, at: start) || startsWith([48, 88], in: units, at: start) {
            index += 2
            while index < units.count, isHexDigit(units[index]) || units[index] == 95 {
                index += 1
            }
            return index
        }

        while index < units.count {
            let unit = units[index]
            if isAsciiAlphaNumeric(unit) || unit == 95 || unit == 46 {
                index += 1
            } else {
                break
            }
        }
        return max(index, start + 1)
    }

    nonisolated static func scanIdentifier(in units: [UInt16], from start: Int, language: CodeLanguage) -> Int {
        var index = start + 1
        while index < units.count, isIdentifierPart(units[index], language: language) {
            index += 1
        }
        return index
    }

    nonisolated static func scanMarkupName(in units: [UInt16], from start: Int) -> Int {
        var index = start + 1
        while index < units.count, isMarkupNamePart(units[index]) {
            index += 1
        }
        return index
    }

    nonisolated static func scanOperator(in units: [UInt16], from start: Int) -> Int {
        var index = start + 1
        while index < units.count, isOperatorStart(units[index]) {
            index += 1
        }
        return index
    }

    nonisolated static func scanPrefixedIdentifier(in units: [UInt16], from start: Int) -> Int? {
        let next = start + 1
        guard next < units.count, isAsciiLetter(units[next]) || units[next] == 95 else { return nil }
        var index = next + 1
        while index < units.count, isAsciiAlphaNumeric(units[index]) || units[index] == 95 || units[index] == 46 {
            index += 1
        }
        return index
    }

    nonisolated static func scanSigilVariable(in units: [UInt16], from start: Int) -> Int? {
        let next = start + 1
        guard next < units.count else { return nil }
        if units[next] == 123 {
            return scanUntil([125], in: units, from: next + 1)
        }
        guard isAsciiLetter(units[next]) || units[next] == 95 || isDigit(units[next]) else { return nil }
        var index = next + 1
        while index < units.count, isAsciiAlphaNumeric(units[index]) || units[index] == 95 {
            index += 1
        }
        return index
    }

    nonisolated static func previousNonWhitespaceIndex(in units: [UInt16], before index: Int) -> Int? {
        var cursor = index - 1
        while cursor >= 0 {
            if !isWhitespace(units[cursor]) {
                return cursor
            }
            cursor -= 1
        }
        return nil
    }

    nonisolated static func nextNonWhitespaceIndex(in units: [UInt16], after index: Int) -> Int? {
        var cursor = index
        while cursor < units.count {
            if !isWhitespace(units[cursor]) {
                return cursor
            }
            cursor += 1
        }
        return nil
    }

    nonisolated static func isLineLeading(in units: [UInt16], at index: Int) -> Bool {
        var cursor = index - 1
        while cursor >= 0, !isNewline(units[cursor]) {
            if !isWhitespace(units[cursor]) {
                return false
            }
            cursor -= 1
        }
        return true
    }

    nonisolated static func isLikelyObjectKey(in units: [UInt16], end: Int) -> Bool {
        guard let next = nextNonWhitespaceIndex(in: units, after: end) else { return false }
        return units[next] == 58
    }

    nonisolated static func looksLikeRustCharLiteral(in units: [UInt16], at start: Int) -> Bool {
        var index = start + 1
        if index < units.count, units[index] == 92 {
            index += 2
        } else {
            index += 1
        }
        return index < units.count && units[index] == 39
    }

    nonisolated static func looksLikeTypeName(_ word: String) -> Bool {
        guard let first = word.unicodeScalars.first else { return false }
        return CharacterSet.uppercaseLetters.contains(first) && word.count > 1
    }

    nonisolated static func looksLikeConstant(_ word: String) -> Bool {
        var hasUppercase = false
        var hasLetter = false
        for scalar in word.unicodeScalars {
            if CharacterSet.lowercaseLetters.contains(scalar) {
                return false
            }
            if CharacterSet.uppercaseLetters.contains(scalar) {
                hasUppercase = true
                hasLetter = true
            } else if CharacterSet.letters.contains(scalar) {
                hasLetter = true
            }
        }
        return hasLetter && hasUppercase && word.contains("_")
    }

    nonisolated static func isWhitespace(_ unit: UInt16) -> Bool {
        unit == 9 || unit == 10 || unit == 11 || unit == 12 || unit == 13 || unit == 32
    }

    nonisolated static func isNewline(_ unit: UInt16) -> Bool {
        unit == 10 || unit == 13
    }

    nonisolated static func isDigit(_ unit: UInt16) -> Bool {
        unit >= 48 && unit <= 57
    }

    private nonisolated static func isAsciiLetter(_ unit: UInt16) -> Bool {
        (unit >= 65 && unit <= 90) || (unit >= 97 && unit <= 122)
    }

    private nonisolated static func isAsciiAlphaNumeric(_ unit: UInt16) -> Bool {
        isAsciiLetter(unit) || isDigit(unit)
    }

    private nonisolated static func isHexDigit(_ unit: UInt16) -> Bool {
        isDigit(unit) || (unit >= 65 && unit <= 70) || (unit >= 97 && unit <= 102)
    }

    nonisolated static func isIdentifierStart(_ unit: UInt16, language: CodeLanguage) -> Bool {
        isAsciiLetter(unit) || unit == 95 || (unit == 36 && (language == .javascript || language == .typescript || language == .php || language == .ruby))
    }

    private nonisolated static func isIdentifierPart(_ unit: UInt16, language: CodeLanguage) -> Bool {
        isAsciiAlphaNumeric(unit) || unit == 95 || (unit == 36 && (language == .javascript || language == .typescript || language == .php || language == .ruby))
    }

    nonisolated static func isMarkupNameStart(_ unit: UInt16) -> Bool {
        isAsciiLetter(unit) || unit == 95 || unit == 58
    }

    private nonisolated static func isMarkupNamePart(_ unit: UInt16) -> Bool {
        isAsciiAlphaNumeric(unit) || unit == 95 || unit == 45 || unit == 46 || unit == 58
    }

    nonisolated static func isOperatorStart(_ unit: UInt16) -> Bool {
        switch unit {
        case 33, 37, 38, 42, 43, 45, 47, 60, 61, 62, 63, 92, 94, 124, 126:
            return true
        default:
            return false
        }
    }

    nonisolated static func isPunctuation(_ unit: UInt16) -> Bool {
        switch unit {
        case 35, 36, 40, 41, 44, 46, 58, 59, 64, 91, 93, 95, 123, 125:
            return true
        default:
            return false
        }
    }
}
