// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit

extension SmartTextService {
    nonisolated func syntaxHighlightCacheKey(
        for text: String,
        language: CodeLanguage,
        length: Int
    ) -> NSString {
        "\(language.rawValue)|\(length)|\(Self.stableSyntaxHash(text))" as NSString
    }

    private nonisolated static func stableSyntaxHash(_ text: String) -> UInt64 {
        var hash: UInt64 = 1_469_598_103_934_665_603
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }

    nonisolated func syntaxColor(for kind: SyntaxTokenKind) -> NSColor {
        // Deliberately close to Zed's fallback capture palette:
        // keyword=purple, string=green, number/boolean=orange, function=blue,
        // type=teal, property=red, comment=gray.
        switch kind {
        case .plain:
            return .labelColor
        case .keyword, .controlKeyword, .preprocessor:
            return .systemPurple
        case .function, .method:
            return .systemBlue
        case .type, .tag:
            return .systemTeal
        case .property:
            return .systemRed
        case .string:
            return .systemGreen
        case .number, .boolean, .constant:
            return .systemOrange
        case .comment:
            return .secondaryLabelColor
        case .variableSpecial, .attribute:
            return .systemPink
        case .operatorSymbol, .punctuation:
            return .secondaryLabelColor
        }
    }

    nonisolated func scanSyntaxTokens(in text: String, language: CodeLanguage) -> [SyntaxToken] {
        guard !text.isEmpty else { return [] }
        let units = Array(text.utf16)
        var tokens: [SyntaxToken] = []
        tokens.reserveCapacity(min(4096, max(64, units.count / 8)))
        var state = SyntaxScanState()
        scanSyntaxTokens(units: units, from: 0, until: units.count, state: &state, language: language) { tokens.append($0) }
        return tokens
    }

    /// Resumable core of the scanner. A position where the loop is about to read the
    /// next token is "top level": no token spans it, so a scan started there with the
    /// recorded `state` produces exactly the tokens a scan from 0 would produce.
    /// Scanning starts at the top-level position `start` and stops at the first top-level
    /// position >= `limit`, which is returned. `checkpoint` sees every top-level position.
    @discardableResult
    nonisolated func scanSyntaxTokens(
        units: [UInt16],
        from start: Int,
        until limit: Int,
        state: inout SyntaxScanState,
        language: CodeLanguage,
        checkpoint: ((Int, SyntaxScanState) -> Void)? = nil,
        emit: (SyntaxToken) -> Void
    ) -> Int {
        if language == .html || language == .xml {
            return scanMarkupSyntaxTokens(units: units, from: start, until: limit, checkpoint: checkpoint, emit: emit)
        }

        let profile = syntaxProfile(for: language)
        var index = start
        var expectingFunctionName = state.expectingFunctionName
        var expectingTypeName = state.expectingTypeName
        defer {
            state = SyntaxScanState(expectingFunctionName: expectingFunctionName, expectingTypeName: expectingTypeName)
        }

        while index < units.count, index < limit {
            checkpoint?(index, SyntaxScanState(expectingFunctionName: expectingFunctionName, expectingTypeName: expectingTypeName))
            let unit = units[index]

            if Self.isWhitespace(unit) {
                index += 1
                continue
            }

            if profile.blockComments,
               unit == 47, Self.matches2(47, 42, in: units, at: index) {
                let end = language == .swift || language == .rust
                    ? Self.scanNestedBlockComment(in: units, from: index + 2)
                    : Self.scanUntil2(42, 47, in: units, from: index + 2)
                emit(SyntaxToken(range: NSRange(location: index, length: end - index), kind: .comment))
                index = end
                expectingFunctionName = false
                expectingTypeName = false
                continue
            }

            if profile.slashLineComments,
               unit == 47, Self.matches2(47, 47, in: units, at: index) {
                let end = Self.scanToLineEnd(in: units, from: index + 2)
                emit(SyntaxToken(range: NSRange(location: index, length: end - index), kind: .comment))
                index = end
                expectingFunctionName = false
                expectingTypeName = false
                continue
            }

            if profile.sqlLineComments,
               unit == 45, Self.matches2(45, 45, in: units, at: index) {
                let end = Self.scanToLineEnd(in: units, from: index + 2)
                emit(SyntaxToken(range: NSRange(location: index, length: end - index), kind: .comment))
                index = end
                expectingFunctionName = false
                expectingTypeName = false
                continue
            }

            if profile.hashLineComments, unit == 35 {
                let end = Self.scanToLineEnd(in: units, from: index + 1)
                emit(SyntaxToken(range: NSRange(location: index, length: end - index), kind: .comment))
                index = end
                expectingFunctionName = false
                expectingTypeName = false
                continue
            }

            if profile.sigilVariables, unit == 36,
               let end = Self.scanSigilVariable(in: units, from: index) {
                emit(SyntaxToken(range: NSRange(location: index, length: end - index), kind: .constant))
                index = end
                continue
            }

            if language == .swift, unit == 64,
               let end = Self.scanPrefixedIdentifier(in: units, from: index) {
                emit(SyntaxToken(range: NSRange(location: index, length: end - index), kind: .attribute))
                index = end
                continue
            }

            if language == .python, unit == 64, Self.isLineLeading(in: units, at: index),
               let end = Self.scanPrefixedIdentifier(in: units, from: index) {
                emit(SyntaxToken(range: NSRange(location: index, length: end - index), kind: .attribute))
                index = end
                continue
            }

            if let stringScan = scanString(in: units, from: index, language: language, profile: profile) {
                let kind: SyntaxTokenKind = Self.isLikelyObjectKey(in: units, end: stringScan.end)
                    ? .property
                    : .string
                emit(SyntaxToken(range: NSRange(location: index, length: stringScan.end - index), kind: kind))
                for escapeRange in stringScan.escapeRanges {
                    emit(SyntaxToken(range: escapeRange, kind: .constant))
                }
                index = stringScan.end
                expectingFunctionName = false
                expectingTypeName = false
                continue
            }

            if Self.isDigit(unit) {
                let end = Self.scanNumber(in: units, from: index)
                emit(SyntaxToken(range: NSRange(location: index, length: end - index), kind: .number))
                index = end
                expectingFunctionName = false
                expectingTypeName = false
                continue
            }

            if Self.isIdentifierStart(unit, language: language) {
                let end = Self.scanIdentifier(in: units, from: index, language: language)
                let word = String(decoding: units[index..<end], as: UTF16.self)
                let classification = classifyIdentifier(
                    word,
                    in: units,
                    start: index,
                    end: end,
                    language: language,
                    profile: profile,
                    expectingFunctionName: expectingFunctionName,
                    expectingTypeName: expectingTypeName
                )
                if case .plain = classification.kind {
                    // Keep ordinary identifiers on the base text color.
                } else {
                    emit(SyntaxToken(range: NSRange(location: index, length: end - index), kind: classification.kind))
                }
                expectingFunctionName = classification.expectsFunctionNameNext
                expectingTypeName = classification.expectsTypeNameNext
                index = end
                continue
            }

            if Self.isOperatorStart(unit) {
                let end = Self.scanOperator(in: units, from: index)
                emit(SyntaxToken(range: NSRange(location: index, length: end - index), kind: .operatorSymbol))
                index = end
                expectingFunctionName = false
                expectingTypeName = false
                continue
            }

            if Self.isPunctuation(unit) {
                emit(SyntaxToken(range: NSRange(location: index, length: 1), kind: .punctuation))
                index += 1
                continue
            }

            index += 1
        }

        return index
    }

    private nonisolated func scanMarkupSyntaxTokens(
        units: [UInt16],
        from start: Int,
        until limit: Int,
        checkpoint: ((Int, SyntaxScanState) -> Void)?,
        emit: (SyntaxToken) -> Void
    ) -> Int {
        let profile = syntaxProfile(for: .html)
        var index = start
        while index < units.count, index < limit {
            checkpoint?(index, SyntaxScanState())
            if units[index] == 60, Self.matches4(60, 33, 45, 45, in: units, at: index) {
                let end = Self.scanUntil3(45, 45, 62, in: units, from: index + 4)
                emit(SyntaxToken(range: NSRange(location: index, length: end - index), kind: .comment))
                index = end
                continue
            }

            guard units[index] == 60 else {
                index += 1
                continue
            }

            emit(SyntaxToken(range: NSRange(location: index, length: 1), kind: .punctuation))
            index += 1
            if index < units.count, units[index] == 47 || units[index] == 33 || units[index] == 63 {
                emit(SyntaxToken(range: NSRange(location: index, length: 1), kind: .punctuation))
                index += 1
            }

            while index < units.count, Self.isWhitespace(units[index]) {
                index += 1
            }

            if index < units.count, Self.isMarkupNameStart(units[index]) {
                let end = Self.scanMarkupName(in: units, from: index)
                emit(SyntaxToken(range: NSRange(location: index, length: end - index), kind: .tag))
                index = end
            }

            while index < units.count {
                let unit = units[index]
                if unit == 62 {
                    emit(SyntaxToken(range: NSRange(location: index, length: 1), kind: .punctuation))
                    index += 1
                    break
                }
                if unit == 47, Self.matches2(47, 62, in: units, at: index) {
                    emit(SyntaxToken(range: NSRange(location: index, length: 2), kind: .punctuation))
                    index += 2
                    break
                }
                if Self.isWhitespace(unit) {
                    index += 1
                    continue
                }
                if unit == 61 {
                    emit(SyntaxToken(range: NSRange(location: index, length: 1), kind: .operatorSymbol))
                    index += 1
                    continue
                }
                if let stringScan = scanString(in: units, from: index, language: .html, profile: profile) {
                    emit(SyntaxToken(range: NSRange(location: index, length: stringScan.end - index), kind: .string))
                    index = stringScan.end
                    continue
                }
                if Self.isMarkupNameStart(unit) {
                    let end = Self.scanMarkupName(in: units, from: index)
                    emit(SyntaxToken(range: NSRange(location: index, length: end - index), kind: .property))
                    index = end
                    continue
                }
                emit(SyntaxToken(range: NSRange(location: index, length: 1), kind: .punctuation))
                index += 1
            }
        }

        return index
    }

    private nonisolated func scanString(
        in units: [UInt16],
        from start: Int,
        language: CodeLanguage,
        profile: SyntaxProfile
    ) -> (end: Int, escapeRanges: [NSRange])? {
        guard start < units.count else { return nil }
        let quote = units[start]
        let isDouble = quote == 34
        let isSingle = quote == 39
        let isBacktick = quote == 96

        guard (isDouble && profile.doubleQuotedStrings) ||
              (isSingle && profile.singleQuotedStrings) ||
              (isBacktick && profile.backtickStrings) else {
            return nil
        }

        if language == .rust, isSingle, !Self.looksLikeRustCharLiteral(in: units, at: start) {
            return nil
        }

        let triple = profile.tripleQuotedStrings &&
            (isDouble || isSingle) &&
            Self.matches3(quote, quote, quote, in: units, at: start)
        var index = start + (triple ? 3 : 1)
        var escapes: [NSRange] = []

        while index < units.count {
            if triple, units[index] == quote, Self.matches3(quote, quote, quote, in: units, at: index) {
                return (min(units.count, index + 3), escapes)
            }

            if !triple, units[index] == quote {
                return (index + 1, escapes)
            }

            if !triple, Self.isNewline(units[index]), !isBacktick || language == .swift {
                return (index, escapes)
            }

            if units[index] == 92 {
                let end = min(units.count, index + 2)
                if end > index + 1 {
                    escapes.append(NSRange(location: index, length: end - index))
                }
                index = end
                continue
            }

            index += 1
        }

        return (units.count, escapes)
    }

    @inline(__always)
    private nonisolated static func matches2(_ a: UInt16, _ b: UInt16, in units: [UInt16], at index: Int) -> Bool {
        index + 1 < units.count && units[index] == a && units[index + 1] == b
    }

    @inline(__always)
    private nonisolated static func matches3(_ a: UInt16, _ b: UInt16, _ c: UInt16, in units: [UInt16], at index: Int) -> Bool {
        index + 2 < units.count && units[index] == a && units[index + 1] == b && units[index + 2] == c
    }

    @inline(__always)
    private nonisolated static func matches4(_ a: UInt16, _ b: UInt16, _ c: UInt16, _ d: UInt16, in units: [UInt16], at index: Int) -> Bool {
        index + 3 < units.count && units[index] == a && units[index + 1] == b && units[index + 2] == c && units[index + 3] == d
    }

    private nonisolated static func scanUntil2(_ a: UInt16, _ b: UInt16, in units: [UInt16], from start: Int) -> Int {
        var i = start
        let limit = units.count - 1
        while i < limit {
            if units[i] == a && units[i + 1] == b { return i + 2 }
            i &+= 1
        }
        return units.count
    }

    private nonisolated static func scanUntil3(_ a: UInt16, _ b: UInt16, _ c: UInt16, in units: [UInt16], from start: Int) -> Int {
        var i = start
        let limit = units.count - 2
        while i < limit {
            if units[i] == a && units[i + 1] == b && units[i + 2] == c { return i + 3 }
            i &+= 1
        }
        return units.count
    }
}
