// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension SmartTextService {
    // MARK: - Code Language Detection

    nonisolated func detectCodeLanguage(in text: String) -> CodeLanguage? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let cacheKey: NSString? = trimmed.count <= Self.codeLanguageCacheCharacterLimit ? trimmed as NSString : nil
        if let cacheKey, let cached = codeLanguageCache.object(forKey: cacheKey) {
            return cached.value
        }

        let analysisText = languageDetectionSample(from: trimmed)

        // Fast-path: valid JSON should be detected even when short.
        if (analysisText.hasPrefix("{") || analysisText.hasPrefix("[")), analysisText.count <= 100_000,
           let data = analysisText.data(using: .utf8), (try? JSONSerialization.jsonObject(with: data)) != nil {
            let detected: CodeLanguage? = .json
            if let cacheKey {
                codeLanguageCache.setObject(CodeLanguageCacheBox(detected), forKey: cacheKey)
            }
            return detected
        }

        let lowerAnalysisText = analysisText.lowercased()
        let markupSignals = detectMarkupSignals(in: analysisText)
        guard analysisText.count > 20 else {
            if markupSignals.isHTML || markupSignals.isXML {
                let detected: CodeLanguage? = markupSignals.isHTML ? .html : .xml
                if let cacheKey {
                    codeLanguageCache.setObject(CodeLanguageCacheBox(detected), forKey: cacheKey)
                }
                return detected
            }
            if let cacheKey {
                codeLanguageCache.setObject(CodeLanguageCacheBox(nil), forKey: cacheKey)
            }
            return nil
        }

        // Markdown documents take a structural fast path. Release notes and READMEs often mix raw HTML,
        // colons and shell snippets; strong Markdown evidence must be scored before weak
        // HTML/Shell/TypeScript hits, or Markdown is misdetected as HTML.
        let markdownSignals = detectMarkdownSignals(in: analysisText)
        let searchedLower = CharacterIndexedText(lowerAnalysisText)
        let hasShellEvidence = hasShellStructuralEvidence(in: lowerAnalysisText, searched: searchedLower)
        let hasFencedCode = Self.codeFences.contains(where: CharacterIndexedText(analysisText).contains)
        if markdownSignals.isHighConfidence && (!hasShellEvidence || hasFencedCode) {
            let detected: CodeLanguage? = .markdown
            if let cacheKey {
                codeLanguageCache.setObject(CodeLanguageCacheBox(detected), forKey: cacheKey)
            }
            return detected
        }

        // Treat as markup only when the structure resembles a real HTML/XML document or fragment.
        // A lone `</`, `class=` or `<T>` is too weak to override Markdown or code.
        if markupSignals.isHTML && !markdownSignals.isMarkdown {
            let detected: CodeLanguage? = .html
            if let cacheKey {
                codeLanguageCache.setObject(CodeLanguageCacheBox(detected), forKey: cacheKey)
            }
            return detected
        }
        if markupSignals.isXML && !markdownSignals.isMarkdown {
            let detected: CodeLanguage? = .xml
            if let cacheKey {
                codeLanguageCache.setObject(CodeLanguageCacheBox(detected), forKey: cacheKey)
            }
            return detected
        }

        // TeX/LaTeX math snippets are structured enough to look like generic code
        // (braces, brackets, indentation), but they should remain text so the preview
        // pipeline can render formulas instead of falling into code preview.
        if LaTeXPreviewRenderer.shouldPreferLaTeXPreview(overCodeDetectionFor: analysisText) {
            if let cacheKey {
                codeLanguageCache.setObject(CodeLanguageCacheBox(nil), forKey: cacheKey)
            }
            return nil
        }

        if looksLikePlainText(analysisText) {
            if let cacheKey {
                codeLanguageCache.setObject(CodeLanguageCacheBox(nil), forKey: cacheKey)
            }
            return nil
        }

        if looksLikeLogOutput(analysisText) {
            if let cacheKey {
                codeLanguageCache.setObject(CodeLanguageCacheBox(nil), forKey: cacheKey)
            }
            return nil
        }

        let structureScore = detectCodeStructure(analysisText)

        var languageScores = detectLanguagePatterns(inLowercased: lowerAnalysisText, searched: searchedLower)
        if markupSignals.isHTML && !markdownSignals.isMarkdown {
            languageScores[.html, default: 0] += 4
        } else {
            languageScores[.html] = nil
        }
        if markupSignals.isXML && !markdownSignals.isMarkdown {
            languageScores[.xml, default: 0] += 4
        } else {
            languageScores[.xml] = nil
        }
        if markdownSignals.isMarkdown {
            languageScores[.markdown, default: 0] += markdownSignals.isHighConfidence ? 4 : 2
        }

        let detected: CodeLanguage? = {
            guard let (language, score) = languageScores.max(by: { $0.value < $1.value }) else {
                if structureScore >= 3 { return .unknown }
                return nil
            }

            // Markdown wins when its score is near the top, so it isn't misdetected as a code language.
            if let markdownScore = languageScores[.markdown] {
                let markdownThreshold = getThreshold(for: .markdown)
                if markdownScore >= markdownThreshold || markdownSignals.isMarkdown {
                    let structuredDataWins =
                        (language == .yaml || language == .json || language == .xml) &&
                        score > markdownScore + 2
                    if language == .markdown ||
                        (score - markdownScore) <= 2 ||
                        (markdownSignals.isMarkdown && !hasShellEvidence && structureScore <= 2 && !structuredDataWins) {
                        return .markdown
                    }
                }
            }

            let isDataLike = (language == .json || language == .yaml || language == .markdown || language == .xml)
            var threshold = getThreshold(for: language)
            if !isDataLike {
                if structureScore <= 1 { threshold += 1 }
                if structureScore >= 4 { threshold = max(3, threshold - 1) }
            }

            if score >= threshold && (isDataLike || structureScore >= 2) {
                return language
            }

            if structureScore >= 3 {
                return .unknown
            }

            return nil
        }()

        if let cacheKey {
            codeLanguageCache.setObject(CodeLanguageCacheBox(detected), forKey: cacheKey)
        }

        return detected
    }

    private nonisolated func languageDetectionSample(from text: String) -> String {
        guard text.count > Self.codeLanguageScanCharacterLimit else { return text }
        return String(text.prefix(Self.codeLanguageScanCharacterLimit))
    }

    private nonisolated func looksLikePlainText(_ text: String) -> Bool {
        // Pure-ASCII fast path avoids Swift Character grapheme segmentation on every byte.
        let asciiFast: Bool? = text.utf8.withContiguousStorageIfAvailable { bytes -> Bool? in
            guard let base = bytes.baseAddress else { return false }
            let count = bytes.count
            var lineCount = 1, currentLineLength = 0, totalLineLength = 0, longParagraphLines = 0
            var hasBrace = false, hasSemicolon = false
            var i = 0
            while i < count {
                let b = base[i]
                if b >= 0x80 || b == 0x0D { return nil }
                if b == 0x0A {
                    totalLineLength &+= currentLineLength
                    if currentLineLength > 100 { longParagraphLines &+= 1 }
                    currentLineLength = 0
                    lineCount &+= 1
                } else {
                    currentLineLength &+= 1
                    if b == 0x7B { hasBrace = true }
                    else if b == 0x3B { hasSemicolon = true }
                }
                i &+= 1
            }
            totalLineLength &+= currentLineLength
            if currentLineLength > 100 { longParagraphLines &+= 1 }
            let avgLineLength = totalLineLength / max(1, lineCount)
            return avgLineLength > 80 && longParagraphLines > 2 && !hasBrace && !hasSemicolon
        } ?? nil
        if let asciiFast { return asciiFast }

        var lineCount = 1
        var currentLineLength = 0
        var totalLineLength = 0
        var longParagraphLines = 0
        var characterCount = 0
        var chineseCount = 0
        var hasBrace = false
        var hasSemicolon = false
        var hasEmptyParens = false
        var hasFatArrow = false
        var previousCharacter: Character?

        func finishLine() {
            totalLineLength += currentLineLength
            if currentLineLength > 100 {
                longParagraphLines += 1
            }
            currentLineLength = 0
        }

        for character in text {
            characterCount += 1

            if character == "\n" {
                finishLine()
                lineCount += 1
                previousCharacter = character
                continue
            }

            currentLineLength += 1
            if character.isChineseCharacter {
                chineseCount += 1
            }
            if character == "{" {
                hasBrace = true
            } else if character == ";" {
                hasSemicolon = true
            }
            if previousCharacter == "(", character == ")" {
                hasEmptyParens = true
            } else if previousCharacter == "=", character == ">" {
                hasFatArrow = true
            }
            previousCharacter = character
        }

        finishLine()

        // Long prose: code usually has short lines
        let avgLineLength = totalLineLength / max(1, lineCount)

        // Average line length over 80 with several very long lines suggests an article
        if avgLineLength > 80 && longParagraphLines > 2 {
            // but not minified JSON/code
            if !hasBrace && !hasSemicolon {
                return true
            }
        }

        let chineseRatio = Double(chineseCount) / Double(max(1, characterCount))
        // Over 30% CJK characters and no obvious code features
        if chineseRatio > 0.3 {
            let hasCodeChars = hasBrace || hasEmptyParens || hasFatArrow
            if !hasCodeChars {
                return true
            }
        }

        return false
    }

    private nonisolated func looksLikeLogOutput(_ text: String) -> Bool {
        let logPatterns = [
            #"\d{4}-\d{2}-\d{2}[T\s]\d{2}:\d{2}:\d{2}"#,  // ISO timestamp
            #"^\[\d{4}-\d{2}-\d{2}"#,                      // [2024-01-01 form
            #"^\d{2}:\d{2}:\d{2}\.\d{3}"#,                 // leading time
            #"(DEBUG|INFO|WARN|ERROR|FATAL|TRACE)\s*[\[:\]]"#,  // log level
            #"^\[\w+\]\s+\d{4}"#,                          // [TAG] 2024 form
        ]

        let sampleText = String(text.prefix(500))
        let options: NSRegularExpression.Options = [.anchorsMatchLines, .caseInsensitive]
        for pattern in logPatterns {
            if let regex = self.regex(for: pattern, options: options),
               regex.numberOfMatches(in: sampleText, range: NSRange(location: 0, length: sampleText.utf16.count)) >= 2 {
                return true
            }
        }
        return false
    }

    private nonisolated func detectCodeStructure(_ text: String) -> Int {
        // Pure-ASCII UTF-8 fast path avoids Swift Character grapheme segmentation.
        let asciiFast: Int? = text.utf8.withContiguousStorageIfAvailable { bytes -> Int? in
            guard let base = bytes.baseAddress else { return 0 }
            let count = bytes.count
            var braceBalance = 0, parenBalance = 0, bracketBalance = 0
            var hasBrace = false, hasParen = false, hasBracket = false
            var lineCount = 1, indentedLines = 0, semicolonLines = 0
            var atLineStart = true, currentIndent = 0, currentLineHasContent = false
            var lastNonWhitespace: UInt8 = 0
            var skipNextLF = false
            var i = 0
            while i < count {
                let b = base[i]
                if b >= 0x80 { return nil }
                i &+= 1
                if skipNextLF {
                    skipNextLF = false
                    if b == 0x0A { continue }
                }
                if b == 0x0D || b == 0x0A {
                    lineCount &+= 1
                    if currentLineHasContent && lastNonWhitespace == 0x3B { semicolonLines &+= 1 }
                    atLineStart = true; currentIndent = 0; currentLineHasContent = false; lastNonWhitespace = 0
                    if b == 0x0D { skipNextLF = true }
                    continue
                }
                if atLineStart {
                    if b == 0x20 { currentIndent &+= 1; continue }
                    if b == 0x09 { currentIndent &+= 4; continue }
                    atLineStart = false
                    if currentIndent >= 4 { indentedLines &+= 1 }
                }
                if b == 0x20 || b == 0x09 { continue }
                currentLineHasContent = true
                lastNonWhitespace = b
                switch b {
                case 0x7B: braceBalance &+= 1; hasBrace = true
                case 0x7D: braceBalance &-= 1
                case 0x28: parenBalance &+= 1; hasParen = true
                case 0x29: parenBalance &-= 1
                case 0x5B: bracketBalance &+= 1; hasBracket = true
                case 0x5D: bracketBalance &-= 1
                default: break
                }
            }
            if currentLineHasContent && lastNonWhitespace == 0x3B { semicolonLines &+= 1 }
            var score = 0
            if hasBrace && abs(braceBalance) <= 2 { score &+= 1 }
            if hasParen && abs(parenBalance) <= 2 { score &+= 1 }
            if hasBracket && abs(bracketBalance) <= 2 { score &+= 1 }
            if indentedLines > lineCount / 3 { score &+= 1 }
            if semicolonLines > lineCount / 4 { score &+= 1 }
            if lineCount >= 3 { score &+= 1 }
            return score
        } ?? nil
        if let asciiFast { return asciiFast }

        var score = 0

        var braceBalance = 0
        var parenBalance = 0
        var bracketBalance = 0
        var hasBrace = false
        var hasParen = false
        var hasBracket = false

        var lineCount = 1
        var indentedLines = 0
        var semicolonLines = 0

        var atLineStart = true
        var currentIndent = 0
        var currentLineHasContent = false
        var lastNonWhitespace: Character?
        var skipNextLF = false

        for ch in text {
            if skipNextLF {
                skipNextLF = false
                if ch == "\n" { continue }
            }

            if ch == "\r" {
                lineCount += 1
                if currentLineHasContent, lastNonWhitespace == ";" {
                    semicolonLines += 1
                }
                atLineStart = true
                currentIndent = 0
                currentLineHasContent = false
                lastNonWhitespace = nil
                skipNextLF = true
                continue
            } else if ch == "\n" {
                lineCount += 1
                if currentLineHasContent, lastNonWhitespace == ";" {
                    semicolonLines += 1
                }
                atLineStart = true
                currentIndent = 0
                currentLineHasContent = false
                lastNonWhitespace = nil
                continue
            }

            if atLineStart {
                if ch == " " {
                    currentIndent += 1
                    continue
                }
                if ch == "\t" {
                    currentIndent += 4
                    continue
                }
                atLineStart = false
                if currentIndent >= 4 {
                    indentedLines += 1
                }
            }

            if ch == " " || ch == "\t" { continue }
            currentLineHasContent = true
            lastNonWhitespace = ch

            switch ch {
            case "{":
                braceBalance += 1
                hasBrace = true
            case "}":
                braceBalance -= 1
            case "(":
                parenBalance += 1
                hasParen = true
            case ")":
                parenBalance -= 1
            case "[":
                bracketBalance += 1
                hasBracket = true
            case "]":
                bracketBalance -= 1
            default:
                break
            }
        }

        if currentLineHasContent, lastNonWhitespace == ";" {
            semicolonLines += 1
        }

        if hasBrace && abs(braceBalance) <= 2 { score += 1 }
        if hasParen && abs(parenBalance) <= 2 { score += 1 }
        if hasBracket && abs(bracketBalance) <= 2 { score += 1 }

        if indentedLines > lineCount / 3 { score += 1 }
        if semicolonLines > lineCount / 4 { score += 1 }
        if lineCount >= 3 { score += 1 }

        return score
    }

    struct MarkupSignals {
        let isHTML: Bool
        let isXML: Bool
    }

    private nonisolated static let markupFastIndicators: [CharacterIndexedText.Needle] = [
        "<!doctype", "<html", "<head", "<body", "</", "/>", "<?xml",
        "<div", "<span", "<p", "<a ", "<ul", "<ol", "<li", "<table",
        "<section", "<article", "<main", "<header", "<footer", "<nav",
        "<img", "<br", "<hr", "<pre", "<code", "<blockquote", "<details", "<summary"
    ].map(CharacterIndexedText.Needle.init)
    private nonisolated static let angleBrackets = ["<", ">"].map(CharacterIndexedText.Needle.init)
    private nonisolated static let htmlRootTags = ["<head", "<body"].map(CharacterIndexedText.Needle.init)
    private nonisolated static let codeFences = ["```", "~~~"].map(CharacterIndexedText.Needle.init)
    private nonisolated static let shellMarks = ["$(", "&&", "||"].map(CharacterIndexedText.Needle.init)

    private nonisolated func detectMarkupSignals(in text: String) -> MarkupSignals {
        let empty = MarkupSignals(isHTML: false, isXML: false)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.angleBrackets.allSatisfy(CharacterIndexedText(trimmed).contains) else { return empty }

        let lower = trimmed.lowercased()
        let searchedLower = CharacterIndexedText(lower)
        guard Self.markupFastIndicators.contains(where: searchedLower.contains) else {
            return empty
        }
        if looksLikeSingleAngleBracketURL(trimmed) { return empty }

        let htmlRoot = lower.hasPrefix("<!doctype html") ||
            lower.hasPrefix("<html") ||
            Self.htmlRootTags.contains(where: searchedLower.contains)

        let htmlTagPattern = #"(?i)</?\s*(?:html|head|body|main|section|article|header|footer|nav|div|span|p|a|ul|ol|li|table|thead|tbody|tr|td|th|h[1-6]|img|br|hr|pre|code|blockquote|details|summary|script|style|form|input|button|label|meta|link|title)(?:\s+[^<>]*)?/?>"#
        let htmlClosingPattern = #"(?i)</\s*(?:html|head|body|main|section|article|header|footer|nav|div|span|p|a|ul|ol|li|table|thead|tbody|tr|td|th|h[1-6]|pre|code|blockquote|details|summary|script|style|form|button|label|title)\s*>"#
        let htmlAttributePattern = #"(?i)<[a-z][a-z0-9:-]*(?:\s+[a-z_:][-a-z0-9_:.]*(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?)+\s*/?>"#
        let htmlTagCount = countMatches(pattern: htmlTagPattern, in: trimmed)
        let htmlClosingCount = countMatches(pattern: htmlClosingPattern, in: trimmed)
        let htmlAttributeCount = countMatches(pattern: htmlAttributePattern, in: trimmed)
        let isHTML = htmlRoot ||
            (htmlTagCount >= 3 && (htmlClosingCount >= 1 || htmlAttributeCount >= 1)) ||
            (htmlTagCount >= 2 && trimmed.first == "<" && trimmed.last == ">")

        let xmlRoot = lower.hasPrefix("<?xml")
        let xmlTagPattern = #"</?\s*[A-Za-z_][A-Za-z0-9_.:-]*(?:\s+[^<>]*)?/?>"#
        let xmlClosingPattern = #"</\s*[A-Za-z_][A-Za-z0-9_.:-]*\s*>"#
        let xmlTagCount = countMatches(pattern: xmlTagPattern, in: trimmed)
        let xmlClosingCount = countMatches(pattern: xmlClosingPattern, in: trimmed)
        let isXML = !isHTML && (xmlRoot || (trimmed.first == "<" && xmlTagCount >= 2 && xmlClosingCount >= 1))

        return MarkupSignals(isHTML: isHTML, isXML: isXML)
    }

    private nonisolated func looksLikeSingleAngleBracketURL(_ text: String) -> Bool {
        guard text.count >= 3, text.first == "<", text.last == ">" else { return false }
        let inner = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !inner.isEmpty else { return false }
        return normalizeURLCandidate(inner) != nil
    }

    // MARK: - Static Language Patterns
    private nonisolated static let languagePatterns: [(CodeLanguage, [(String, Int)])] = [
            (.swift, [
                ("import SwiftUI", 5), ("import UIKit", 5), ("import Foundation", 4),
                ("@State ", 4), ("@Binding ", 4), ("@Published", 4), ("@Observable", 4), ("@Environment", 4),
                ("guard let ", 3), ("if let ", 3), ("case .", 3),
                ("func ", 2), ("print(", 2), ("struct ", 2), ("class ", 2), ("enum ", 2),
                ("var ", 1), ("let ", 1), ("extension ", 2), ("protocol ", 2)
            ]),
            (.python, [
                ("def ", 3), ("import ", 2), ("from ", 2),
                ("if __name__", 5), ("self.", 3), ("elif ", 4),
                ("print(", 2), ("lambda ", 3), ("async def ", 4),
                ("class ", 2), ("except ", 3), ("finally:", 3),
                ("    def ", 4), ("    return", 2)
            ]),
            (.javascript, [
                ("function ", 2), ("const ", 2), ("let ", 1),
                ("console.log", 4), ("document.", 4), ("window.", 4),
                ("require(", 4), ("module.exports", 5),
                ("() =>", 3), ("=> {", 3), ("async ", 2), ("await ", 2)
            ]),
            (.typescript, [
                ("interface ", 4), (": string", 3), (": number", 3), (": boolean", 3),
                (": void", 3), ("<T>", 3), ("type ", 3), ("as ", 2),
                ("readonly ", 3), (": Promise<", 4), ("implements ", 3)
            ]),
            (.java, [
                ("public class ", 5), ("private ", 2), ("protected ", 2),
                ("public static void main", 5), ("System.out", 4),
                ("@Override", 4), ("implements ", 3), ("extends ", 2),
                ("new ", 1), ("throws ", 3), ("import java.", 5)
            ]),
            (.csharp, [
                ("using System", 5), ("namespace ", 4), ("public class ", 4),
                ("Console.Write", 4), ("async Task", 4),
                ("private ", 2), ("void ", 2), ("[", 1),
                ("get;", 3), ("set;", 3)
            ]),
            (.cpp, [
                ("#include <", 5), ("#include \"", 5),
                ("std::", 4), ("cout", 3), ("cin", 3),
                ("int main(", 4), ("nullptr", 4), ("template<", 4),
                ("namespace ", 2), ("public:", 3), ("private:", 3),
                ("->", 1), ("::", 2)
            ]),
            (.go, [
                ("package ", 4), ("func ", 3), ("import (", 5),
                ("fmt.", 4), ("err != nil", 5), ("go ", 2),
                ("chan ", 4), ("defer ", 4), ("interface{}", 4),
                (":= ", 3), ("make(", 3)
            ]),
            (.rust, [
                ("fn ", 3), ("let mut ", 4), ("impl ", 4), ("pub ", 2),
                ("use ", 2), ("mod ", 3), ("match ", 3),
                ("Option<", 4), ("Result<", 4), (".unwrap()", 4),
                ("&self", 4), ("&mut ", 4), ("println!", 4)
            ]),
            (.ruby, [
                ("def ", 3), ("\nend", 2), (" end", 2), ("puts ", 3),
                ("require ", 3), ("attr_", 4), ("do |", 4),
                ("class ", 2), (".each ", 3), (".map ", 3),
                ("#{", 3)
            ]),
            (.php, [
                ("<?php", 5), ("function ", 2), ("echo ", 3),
                ("->", 2), ("::", 2), ("namespace ", 3),
                ("public function", 4), ("private function", 4),
                ("$this->", 4), ("$_", 3)
            ]),
            (.html, [
                ("<!DOCTYPE", 5), ("<html", 5), ("<head>", 4), ("<body>", 4),
                ("<div", 3), ("<span", 3), ("<p>", 2), ("<a href", 3),
                ("</", 2), ("/>", 2), ("class=\"", 3), ("id=\"", 3)
            ]),
            (.xml, [
                ("<?xml", 5), ("<xml", 4), ("xmlns", 3), ("</", 2),
                ("/>", 2)
            ]),
            (.css, [
                ("color:", 2), ("background-color:", 3), ("margin:", 2), ("padding:", 2),
                ("display:", 2), ("position:", 2), ("font-size:", 2), ("border-radius:", 3),
                ("@media", 4), ("@keyframes", 4), ("@import", 3),
                ("px;", 2), ("em;", 2), ("rem;", 2),
                ("{", 1), ("}", 1)
            ]),
            (.sql, [
                ("SELECT ", 4), ("FROM ", 3), ("WHERE ", 3), ("INSERT INTO", 4),
                ("UPDATE ", 3), ("DELETE FROM", 4), ("CREATE TABLE", 5),
                ("JOIN ", 3), ("ORDER BY", 3), ("GROUP BY", 3),
                ("LEFT JOIN", 4), ("INNER JOIN", 4), ("PRIMARY KEY", 4)
            ]),
            (.shell, [
                ("#!/bin/bash", 5), ("#!/bin/sh", 5), ("#!/usr/bin/env", 5),
                ("echo ", 2), ("if [", 3), ("fi", 3), ("done", 3),
                ("export ", 3), ("source ", 3), ("$(", 3),
                ("&&", 2), ("||", 2)
            ]),
            (.json, [
                ("{\"", 4), ("\":", 3), ("\": \"", 3), ("\": [", 3),
                ("\": {", 3), ("null", 2), ("true", 1), ("false", 1),
                // Swift/Xcode-formatted JSON (spaces around the colon)
                ("\" : \"", 4), ("\" : {", 4), ("\" : [", 4), ("\" :", 3),
                ("{\n", 3), ("[\n", 3)
            ]),
            (.yaml, [
                ("---", 3), ("  - ", 3), ("    ", 1),
                (": |", 4), (": >", 4)
            ]),
            (.markdown, [
                ("# ", 2), ("## ", 2), ("### ", 2),
                ("**", 2), ("```", 4), ("](http", 4),
                ("- [ ]", 4), ("- [x]", 4), ("![", 3)
            ])
    ]

    private nonisolated static let languagePatternsLowercased: [(CodeLanguage, [(CharacterIndexedText.Needle, Int)])] = {
        languagePatterns.map { language, patterns in
            (language, patterns.map { (CharacterIndexedText.Needle($0.0.lowercased()), $0.1) })
        }
    }()

    private nonisolated static let swiftMarks = ["guard ", "@", "func "].map(CharacterIndexedText.Needle.init)
    private nonisolated static let javaScriptMarks = ["console.", "document.", "=>"].map(CharacterIndexedText.Needle.init)

    /// - Parameter searched: `lower`, prepared for the some two hundred searches here.
    private nonisolated func detectLanguagePatterns(inLowercased lower: String, searched: CharacterIndexedText) -> [CodeLanguage: Int] {
        var scores: [CodeLanguage: Int] = [:]

        for (language, patternList) in Self.languagePatternsLowercased {
            for (pattern, weight) in patternList {
                if searched.contains(pattern) {
                    scores[language, default: 0] += weight
                }
            }
        }

        // Distinguish Swift from JavaScript (both have let, const)
        if let swiftScore = scores[.swift], let jsScore = scores[.javascript] {
            if Self.swiftMarks.contains(where: searched.contains) {
                scores[.swift] = swiftScore + 3
            }
            if Self.javaScriptMarks.contains(where: searched.contains) {
                scores[.javascript] = jsScore + 3
            }
        }

        // Shell's "fi" / "done" / "source" and TypeScript's "as" are very common in English prose,
        // release notes and path descriptions. Without line-level structural evidence, damp them so
        // Markdown and plain text aren't misdetected as Shell or TypeScript.
        if scores[.shell] != nil, !hasShellStructuralEvidence(in: lower, searched: searched) {
            scores[.shell] = nil
        }

        if scores[.typescript] != nil, !hasTypeScriptStructuralEvidence(in: lower) {
            scores[.typescript] = nil
        }

        // Keyword hits such as `null`, `true` or `"term":` are common in prose.
        // A JSON document must open with an object or array.
        if scores[.json] != nil, !Self.opensJSONContainer(lower) {
            scores[.json] = nil
        }

        if scores[.yaml] != nil, !Self.hasYAMLMappingLines(lower) {
            scores[.yaml] = nil
        }

        return scores
    }

    /// - Parameter searched: `lowercasedText` prepared for searches, if the caller has it.
    nonisolated func hasShellStructuralEvidence(in lowercasedText: String, searched: CharacterIndexedText? = nil) -> Bool {
        if lowercasedText.hasPrefix("#!/bin/") || lowercasedText.hasPrefix("#!/usr/bin/env") {
            return true
        }

        if Self.shellMarks.contains(where: (searched ?? CharacterIndexedText(lowercasedText)).contains) {
            return true
        }

        for line in lowercasedText.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("echo ") ||
                trimmed.hasPrefix("export ") ||
                trimmed.hasPrefix("source ") ||
                trimmed.hasPrefix("if [") ||
                trimmed == "fi" ||
                trimmed == "done" {
                return true
            }
        }

        return false
    }

    nonisolated static func opensJSONContainer(_ text: String) -> Bool {
        for unit in text.utf8 {
            switch unit {
            case 0x20, 0x09, 0x0A, 0x0D: continue
            case UInt8(ascii: "{"), UInt8(ascii: "["): return true
            default: return false
            }
        }
        return false
    }

    /// True when at least two lines look like YAML mappings (`key: value`, `key:`,
    /// or `- key: value`), or the text opens with a `---` document marker
    /// followed by one such line.
    nonisolated static func hasYAMLMappingLines(_ text: String) -> Bool {
        var mappingLines = 0
        var sawDocumentMarker = false
        var lineNumber = 0
        for rawLine in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline).prefix(400) {
            lineNumber += 1
            var line = rawLine.drop { $0 == " " || $0 == "\t" }
            if lineNumber == 1, line.hasPrefix("---") { sawDocumentMarker = true; continue }
            if line.hasPrefix("- ") { line = line.dropFirst(2) }
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { continue }
            let key = line[..<colon]
            let keyIsPlain = key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." }
            let keyIsQuoted = key.count >= 2 && (key.first == "\"" || key.first == "'") && key.last == key.first
            guard keyIsPlain || keyIsQuoted else { continue }
            let afterColon = line[line.index(after: colon)...]
            guard afterColon.isEmpty || afterColon.first == " " else { continue }
            mappingLines += 1
            if mappingLines >= 2 || (sawDocumentMarker && mappingLines >= 1) { return true }
        }
        return false
    }

    private nonisolated func hasTypeScriptStructuralEvidence(in lowercasedText: String) -> Bool {
        for line in lowercasedText.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("interface "), trimmed.contains("{") {
                return true
            }

            if trimmed.hasPrefix("type "), trimmed.contains("=") {
                return true
            }

            if (trimmed.contains(": string") ||
                trimmed.contains(": number") ||
                trimmed.contains(": boolean") ||
                trimmed.contains(": void") ||
                trimmed.contains(": promise<")),
               trimmed.contains(";") || trimmed.contains(")") || trimmed.contains("{") || trimmed.contains("=") {
                return true
            }

            if trimmed.contains("<t>") && (trimmed.contains("=>") || trimmed.contains("function ")) {
                return true
            }
        }

        return false
    }

    private nonisolated func getThreshold(for language: CodeLanguage) -> Int {
        switch language {
        case .swift:
            return 4  // Swift snippets are often short
        case .python, .java, .go, .rust, .php:
            return 5  // distinctive features
        case .javascript, .typescript:
            return 6  // easily confused with other languages
        case .html, .xml, .sql, .shell:
            return 4  // distinctive features
        case .css:
            return 5
        case .json, .yaml:
            return 6  // needs more evidence
        case .markdown:
            return 4
        case .cpp, .csharp, .ruby:
            return 5
        case .unknown:
            return 3
        }
    }
}
