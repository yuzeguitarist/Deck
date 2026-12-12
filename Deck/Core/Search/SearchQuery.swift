// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated struct SearchQueryTag: Sendable, Equatable, Hashable {
    let id: Int
    let name: String
    let isImportant: Bool

    init(id: Int, name: String, isImportant: Bool = false) {
        self.id = id
        self.name = name
        self.isImportant = isImportant
    }
}

nonisolated struct SearchDateRange: Sendable, Equatable, Hashable {
    let startTimestamp: Int64
    let endTimestamp: Int64

    func contains(_ timestamp: Int64) -> Bool {
        timestamp >= startTimestamp && timestamp < endTimestamp
    }
}

nonisolated struct SearchFacetHints: Sendable, Equatable {
    var itemTypes: [String] = []
    var matchesFileURLPasteboard: Bool = false
    var pasteboardTypes: [String] = []
    var fileExtensions: [String] = []
    var matchesLAN: Bool = false
    var matchingTagIDs: [Int] = []
    var dateRange: SearchDateRange? = nil

    var isEmpty: Bool {
        itemTypes.isEmpty &&
        !matchesFileURLPasteboard &&
        pasteboardTypes.isEmpty &&
        fileExtensions.isEmpty &&
        !matchesLAN &&
        matchingTagIDs.isEmpty &&
        dateRange == nil
    }
}

nonisolated struct SearchQueryTerm: Sendable, Equatable {
    let raw: String
    let lowercased: String
    let normalizedNoSpaces: String
    let isQuoted: Bool
    let facetHints: SearchFacetHints
    var multiWordAppAlias: String? = nil

    var hasFacetHints: Bool {
        !facetHints.isEmpty
    }
}

/// Tokenized search query supporting Paste-style multi-keyword faceted matching,
/// quoted exact phrases, bilingual type/format/date/tag hints, and bundle-name app resolution.
nonisolated struct SearchQuery: Sendable, Equatable {
    static let maxFacetedTerms = 12
    static let importantTagID = -2
    static let fileURLPasteboardType = "public.file-url"

    let raw: String
    let terms: [SearchQueryTerm]
    private let fileTypeSelected: Bool

    var isEmpty: Bool {
        raw.isEmpty || terms.isEmpty
    }

    /// True when the query is a single unquoted word with no metadata facet aliases.
    /// Callers can route this through the fast single-term literal/FTS path with zero overhead.
    var isSinglePlainTerm: Bool {
        terms.count == 1 && !terms[0].isQuoted && !terms[0].hasFacetHints
            && !SearchAppAliases.hasAlias(forQuery: terms[0].raw)
    }

    var isSingleQuotedPhrase: Bool {
        terms.count == 1 && terms[0].isQuoted
    }

    var isSingleTypeHint: Bool {
        terms.count == 1 && !terms[0].isQuoted && !terms[0].facetHints.itemTypes.isEmpty
    }

    var isMultiTerm: Bool {
        terms.count > 1
    }

    var usesFacetedSearch: Bool {
        !isEmpty && (!isSinglePlainTerm || raw != terms[0].raw)
    }

    var hasFileOrImageContext: Bool {
        fileTypeSelected || terms.contains {
            let hints = $0.facetHints
            return hints.matchesFileURLPasteboard || hints.itemTypes.contains("file") || hints.itemTypes.contains("image")
        }
    }

    /// The file type can be a keyword, a typed rule or a selected panel category.
    var filenameConstraint: (stem: SearchQueryTerm, format: SearchQueryTerm)? {
        guard terms.count >= 2, hasFileOrImageContext else { return nil }

        var stem: SearchQueryTerm?
        var format: SearchQueryTerm?
        for term in terms where !term.isQuoted {
            if SearchQueryMatcher.isUnquotedSingleASCIIAlnum(term, isMultiTerm: true) {
                guard stem == nil else { return nil }
                stem = term
            } else if !term.facetHints.pasteboardTypes.isEmpty || !term.facetHints.fileExtensions.isEmpty {
                guard format == nil else { return nil }
                format = term
            }
        }
        guard let stem, let format else { return nil }
        return (stem, format)
    }

    /// Use the parsed term after removing outer quotes or collapsing repeated words.
    var contiguousPhrase: String {
        if terms.count == 1 {
            return terms[0].raw
        }
        if let app = terms.first?.multiWordAppAlias, terms.allSatisfy({ $0.multiWordAppAlias == app }) {
            return app
        }
        return raw
    }

    init(
        _ raw: String,
        tags: [SearchQueryTag] = [],
        fileTypeSelected: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        self.raw = trimmed
        self.fileTypeSelected = fileTypeSelected
        guard !trimmed.isEmpty else {
            self.terms = []
            return
        }

        let rawTokens = Self.tokenize(trimmed)
        guard !rawTokens.isEmpty else {
            self.terms = []
            return
        }

        let mergedTags = Self.mergeMultiWordTokens(rawTokens, tags: tags)
        let tokenized = Self.splitUnspacedCJKCompoundTokens(
            mergedTags,
            tags: tags,
            now: now,
            calendar: calendar
        )
        if tokenized.count > Self.maxFacetedTerms {
            let lower = trimmed.lowercased()
            let noSpaces = Self.removingSpaces(lower)
            self.terms = [
                SearchQueryTerm(
                    raw: trimmed,
                    lowercased: lower,
                    normalizedNoSpaces: noSpaces,
                    isQuoted: false,
                    facetHints: SearchFacetHints()
                )
            ]
            return
        }

        var deduplicated: [SearchQueryTerm] = []
        deduplicated.reserveCapacity(tokenized.count)
        var seen: Set<String> = []
        seen.reserveCapacity(tokenized.count)

        for token in tokenized {
            let lower = token.raw.lowercased()
            // The type filter in "code vs code" does not consume the last word of the alias.
            let scope = token.multiWordAppAlias?.lowercased() ?? (token.isQuoted ? "q" : "u")
            let key = "\(scope):\(lower)"
            guard seen.insert(key).inserted else { continue }
            let noSpaces = Self.removingSpaces(lower)
            let hints = token.isQuoted || token.multiWordAppAlias != nil
                ? SearchFacetHints()
                : Self.facetHints(for: lower, noSpaces: noSpaces, tags: tags, now: now, calendar: calendar)
            deduplicated.append(
                SearchQueryTerm(
                    raw: token.raw,
                    lowercased: lower,
                    normalizedNoSpaces: noSpaces,
                    isQuoted: token.isQuoted,
                    facetHints: hints,
                    multiWordAppAlias: token.multiWordAppAlias
                )
            )
        }

        self.terms = deduplicated
    }

    // MARK: - Tokenization

    private struct RawToken {
        let raw: String
        let isQuoted: Bool
        var multiWordAppAlias: String? = nil
    }

    private static func tokenize(_ text: String) -> [RawToken] {
        let chars = Array(text)
        let count = chars.count
        var result: [RawToken] = []
        var i = 0

        while i < count {
            while i < count, chars[i].isWhitespace {
                i += 1
            }
            guard i < count else { break }

            if chars[i] == "\"" {
                // Only treat as a quoted phrase when a non-empty closing quote ends on a token boundary.
                var close = i + 1
                while close < count, chars[close] != "\"" {
                    close += 1
                }
                if close < count,
                   close > i + 1,
                   (close + 1 == count || chars[close + 1].isWhitespace) {
                    let inner = String(chars[(i + 1)..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !inner.isEmpty {
                        result.append(RawToken(raw: inner, isQuoted: true))
                        i = close + 1
                        continue
                    }
                }
            }

            let start = i
            while i < count, !chars[i].isWhitespace {
                i += 1
            }
            let word = String(chars[start..<i])
            if !word.isEmpty {
                result.append(RawToken(raw: word, isQuoted: false))
            }
        }

        return result
    }

    /// Tags are atomic. An unquoted app alias also permits its words to occur separately in the text.
    private static func mergeMultiWordTokens(_ tokens: [RawToken], tags: [SearchQueryTag]) -> [RawToken] {
        guard tokens.count >= 2 else { return tokens }

        var multiWordNames = SearchAppAliases.multiWordAliases
        var tagNames = Set<[String]>()
        for tag in tags {
            let words = tag.name
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
            if words.count >= 2 && words.count <= 4 {
                multiWordNames.append(words)
                tagNames.insert(words)
            }
        }
        // Longest multi-word name first so specific tags win over shorter prefixes.
        multiWordNames.sort { $0.count > $1.count }

        var merged: [RawToken] = []
        merged.reserveCapacity(tokens.count)
        var i = 0
        while i < tokens.count {
            if !tokens[i].isQuoted {
                var matchedWords: [String]?
                for words in multiWordNames {
                    let len = words.count
                    guard i + len <= tokens.count else { continue }
                    var allMatch = true
                    for offset in 0..<len {
                        if tokens[i + offset].isQuoted || tokens[i + offset].raw.lowercased() != words[offset] {
                            allMatch = false
                            break
                        }
                    }
                    if allMatch {
                        matchedWords = words
                        break
                    }
                }
                if let words = matchedWords {
                    let group = tokens[i..<(i + words.count)]
                    let combined = group.map(\.raw).joined(separator: " ")
                    // Preserve the alias as one term if expanding its words would exhaust the query budget.
                    if tagNames.contains(words) || tokens.count > Self.maxFacetedTerms {
                        merged.append(RawToken(raw: combined, isQuoted: false))
                    } else {
                        for word in group {
                            merged.append(RawToken(raw: word.raw, isQuoted: false, multiWordAppAlias: combined))
                        }
                    }
                    i += words.count
                    continue
                }
            }
            merged.append(tokens[i])
            i += 1
        }
        return merged
    }

    private static let highConfidenceCJKTypeCompoundAliases: [String] = [
        "纯文本", "富文本", "局域网",
        "图片", "截图", "文件", "代码", "链接", "网址", "网页", "颜色", "色值"
    ]

    private static let mediaSuffixCJKCompoundAliases: [String] = [
        "图片", "截图"
    ]

    private static let cjkGrammarParticles: Set<Character> = [
        "的", "了", "吗", "呢", "把", "被", "在", "是", "和", "与", "或",
        "不", "没", "着", "过", "么", "啊", "吧", "呀"
    ]

    private enum CompoundAtomCategory: Hashable {
        case app
        case itemType
        case format
        case date
        case lan
    }

    /// Conservatively splits an unquoted unspaced CJK compound token (e.g. `微信图片`, `访达截图`,
    /// `微信发票`, `发票图片`) when it combines compatible high-confidence facets or starts/ends with
    /// a high-confidence `>= 2`-char CJK app alias (or media suffix / script-boundary type alias)
    /// leaving a meaningful remainder. `SearchQuery.contiguousPhrase` preserves the original raw
    /// query so literal CJK hits still rank strictly first in Tier 3.
    private static func splitUnspacedCJKCompoundTokens(
        _ tokens: [RawToken],
        tags: [SearchQueryTag],
        now: Date,
        calendar: Calendar
    ) -> [RawToken] {
        var output: [RawToken] = []
        output.reserveCapacity(tokens.count)

        for token in tokens {
            guard !token.isQuoted,
                  let parts = splitSingleCJKCompoundToken(token.raw, tags: tags, now: now, calendar: calendar) else {
                output.append(token)
                continue
            }
            for part in parts {
                output.append(RawToken(raw: part, isQuoted: false))
            }
        }
        return output
    }

    private static func splitSingleCJKCompoundToken(
        _ raw: String,
        tags: [SearchQueryTag],
        now: Date,
        calendar: Calendar
    ) -> [String]? {
        // Bound the split-point search to short compounds, including an app alias and a 24-character stem.
        guard raw.count <= 32 else { return nil }
        let lower = raw.lowercased()
        let chars = Array(lower)
        let count = chars.count
        guard count >= 4,
              containsHan(lower),
              isCompoundSplittableRun(lower) else {
            return nil
        }

        // Never split a token that is already a recognized single facet or app alias
        // (e.g. "文件夹", "企业微信", "系统偏好设置", "谷歌浏览器", or a custom tag name).
        let wholeNoSpaces = removingSpaces(lower)
        if !facetHints(for: lower, noSpaces: wholeNoSpaces, tags: tags, now: now, calendar: calendar).isEmpty
            || SearchAppAliases.hasAlias(forQuery: lower) {
            return nil
        }

        let rawChars = Array(raw)
        let preservesIndices = rawChars.count == count
        func slice(_ range: Range<Int>) -> String {
            preservesIndices ? String(rawChars[range]) : String(chars[range])
        }

        // Classify an atom for pure alias+alias splitting. Only high-confidence CJK app aliases
        // participate (so everyday nouns like "信息", "预览", "天气", "音乐", "地图" never trigger
        // bogus splits on phrases like "图片信息", "图片预览", "今天天气", "天气图片").
        func compoundAtomCategory(_ piece: String) -> CompoundAtomCategory? {
            guard piece.count >= 2 else { return nil }
            if SearchAppAliases.isHighConfidenceCJKCompoundAlias(piece) {
                return .app
            }
            let hints = facetHints(for: piece, noSpaces: piece, tags: [], now: now, calendar: calendar)
            if hints.dateRange != nil { return .date }
            if !hints.pasteboardTypes.isEmpty { return .format }
            if !hints.itemTypes.isEmpty { return .itemType }
            if hints.matchesLAN { return .lan }
            return nil
        }

        // Rule A: Compatible pure alias+alias compound (2-part or 3-part) with distinct categories,
        // e.g. 微信图片 (app+type), 访达截图 (app+type), 图片访达 (type+app), 微信png (app+format),
        // 今天微信图片 (date+app+type), 今天图片 (date+type). Rejects contradictory dual-type pairs
        // such as 颜色代码, 图片链接, 网页截图, 代码截图, 文本文件, 代码文件.
        for split in stride(from: count - 2, through: 2, by: -1) {
            let left = String(chars[0..<split])
            let right = String(chars[split..<count])
            if let leftCat = compoundAtomCategory(left),
               let rightCat = compoundAtomCategory(right),
               leftCat != rightCat {
                return [slice(0..<split), slice(split..<count)]
            }
        }
        if count >= 6 {
            for firstSplit in stride(from: count - 4, through: 2, by: -1) {
                let first = String(chars[0..<firstSplit])
                guard let firstCat = compoundAtomCategory(first) else { continue }
                for secondSplit in stride(from: count - 2, through: firstSplit + 2, by: -1) {
                    let second = String(chars[firstSplit..<secondSplit])
                    let third = String(chars[secondSplit..<count])
                    if let secondCat = compoundAtomCategory(second),
                       let thirdCat = compoundAtomCategory(third),
                       firstCat != secondCat, firstCat != thirdCat, secondCat != thirdCat {
                        return [
                            slice(0..<firstSplit),
                            slice(firstSplit..<secondSplit),
                            slice(secondSplit..<count)
                        ]
                    }
                }
            }
        }

        // Rule B: High-confidence >= 2-char CJK app alias at prefix or suffix + meaningful remainder
        // (e.g. 微信发票, 访达合同, 备忘录密码, 企业微信报销, 发票微信).
        for alias in SearchAppAliases.highConfidenceCJKCompoundAliases {
            let aliasLen = alias.count
            guard count >= aliasLen + 2 else { continue }
            if lower.hasPrefix(alias) {
                let rest = String(chars[aliasLen..<count])
                if isMeaningfulCompoundRemainder(rest, maxCJKLength: 6) {
                    return [slice(0..<aliasLen), slice(aliasLen..<count)]
                }
            } else if lower.hasSuffix(alias) {
                let split = count - aliasLen
                let rest = String(chars[0..<split])
                if isMeaningfulCompoundRemainder(rest, maxCJKLength: 6) {
                    return [slice(0..<split), slice(split..<count)]
                }
            }
        }

        // Rule C1: Script-boundary CJK type alias + pure ASCII remainder at prefix or suffix
        // (e.g. 图片sunset, sunset图片, 代码swift, 截图error). Unambiguous because natural Chinese
        // noun phrases do not glue ASCII words onto a type keyword.
        for alias in highConfidenceCJKTypeCompoundAliases {
            let aliasLen = alias.count
            guard count >= aliasLen + 2 else { continue }
            if lower.hasPrefix(alias) {
                let rest = String(chars[aliasLen..<count])
                if !containsHan(rest), isMeaningfulCompoundRemainder(rest, maxCJKLength: 0) {
                    return [slice(0..<aliasLen), slice(aliasLen..<count)]
                }
            } else if lower.hasSuffix(alias) {
                let split = count - aliasLen
                let rest = String(chars[0..<split])
                if !containsHan(rest), isMeaningfulCompoundRemainder(rest, maxCJKLength: 0) {
                    return [slice(0..<split), slice(split..<count)]
                }
            }
        }

        // Rule C2: Unambiguous media suffix ("图片"/"截图") with a concise content modifier prefix
        // (e.g. 发票图片, 报销截图, 合同图片). Refuses prefixes that are themselves type/app/date
        // nouns (e.g. 天气图片, 网页截图, 代码截图, 照片图片) and never splits prefix-type prose
        // phrases like 图片信息, 图片预览, 图片压缩, 代码规范, 文件系统, 颜色搭配, 网页设计.
        for alias in mediaSuffixCJKCompoundAliases {
            let aliasLen = alias.count
            guard count >= aliasLen + 2, lower.hasSuffix(alias) else { continue }
            let split = count - aliasLen
            let rest = String(chars[0..<split])
            guard isMeaningfulCompoundRemainder(rest, maxCJKLength: 3),
                  !SearchAppAliases.hasAlias(forQuery: rest),
                  facetHints(for: rest, noSpaces: rest, tags: tags, now: now, calendar: calendar).isEmpty else {
                continue
            }
            return [slice(0..<split), slice(split..<count)]
        }

        return nil
    }

    private static func isCompoundSplittableRun(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let isHan = (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x20000...0x2A6DF).contains(v)
            let isASCIIAlnum = (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
            if !isHan && !isASCIIAlnum {
                return false
            }
        }
        return true
    }

    private static func isMeaningfulCompoundRemainder(_ rest: String, maxCJKLength: Int) -> Bool {
        guard rest.count >= 2 else { return false }
        for ch in rest where cjkGrammarParticles.contains(ch) {
            return false
        }
        if containsHan(rest) {
            return rest.count <= maxCJKLength
        }
        return rest.count <= 24
    }

    private static func containsHan(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || (0x20000...0x2A6DF).contains(scalar.value)
        }
    }

    // MARK: - Facet Aliases

    /// Canonical rule content-type identifier (`image`, `file`, `code`, `url`, `text`, `color`, `lan`)
    /// for English and Simplified Chinese aliases. Shared with explicit `type:` search rules.
    static func contentTypeRuleName(for rawToken: String) -> String? {
        switch rawToken.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "image", "images", "img", "photo", "photos", "picture", "pictures", "pic", "pics",
             "screenshot", "screenshots", "图片", "照片", "图像", "截图":
            return "image"
        case "file", "files", "文件", "文件夹":
            return "file"
        case "code", "snippet", "snippets", "代码", "代码片段":
            return "code"
        case "url", "urls", "link", "links", "web", "website", "链接", "网址", "网页":
            return "url"
        case "text", "plain", "plaintext", "txt", "richtext", "文本", "文字", "纯文本", "富文本":
            return "text"
        case "color", "colors", "colour", "colours", "hex", "颜色", "色彩", "色值":
            return "color"
        case "lan", "nearby", "局域网":
            return "lan"
        default:
            return nil
        }
    }

    private static func facetHints(
        for lowercased: String,
        noSpaces: String,
        tags: [SearchQueryTag],
        now: Date,
        calendar: Calendar
    ) -> SearchFacetHints {
        var hints = SearchFacetHints()

        switch lowercased {
        case "image", "images", "img", "photo", "photos", "picture", "pictures", "pic", "pics",
             "screenshot", "screenshots", "图片", "照片", "图像", "截图":
            hints.itemTypes = ["image"]
        case "file", "files", "文件", "文件夹":
            hints.itemTypes = ["file"]
            hints.matchesFileURLPasteboard = true
        case "code", "snippet", "snippets", "代码", "代码片段":
            hints.itemTypes = ["code"]
        case "url", "urls", "link", "links", "web", "website", "链接", "网址", "网页":
            hints.itemTypes = ["url"]
        case "text", "plain", "plaintext", "txt", "文本", "文字", "纯文本":
            hints.itemTypes = ["text", "richText"]
        case "richtext", "富文本":
            hints.itemTypes = ["richText"]
        case "color", "colors", "colour", "colours", "hex", "颜色", "色彩", "色值":
            hints.itemTypes = ["color"]
        case "lan", "nearby", "局域网":
            hints.matchesLAN = true
        default:
            break
        }

        let formatToken = lowercased.hasPrefix(".") ? String(lowercased.dropFirst()) : lowercased
        switch formatToken {
        case "png":
            hints.pasteboardTypes = ["public.png"]
        case "jpg", "jpeg":
            hints.pasteboardTypes = ["public.jpeg"]
            hints.fileExtensions = ["jpg", "jpeg"]
        case "tif", "tiff":
            hints.pasteboardTypes = ["public.tiff"]
            hints.fileExtensions = ["tif", "tiff"]
        case "gif":
            hints.pasteboardTypes = ["com.compuserve.gif"]
        case "heic", "heif":
            hints.pasteboardTypes = ["public.heic", "public.heif"]
            hints.fileExtensions = ["heic", "heif"]
        case "webp":
            hints.pasteboardTypes = ["org.webmproject.webp"]
        case "bmp":
            hints.pasteboardTypes = ["com.microsoft.bmp"]
        case "htm", "html":
            hints.fileExtensions = ["htm", "html"]
        case "yml", "yaml":
            hints.fileExtensions = ["yml", "yaml"]
        case "md", "markdown":
            hints.fileExtensions = ["md", "markdown"]
        case "rtf":
            hints.pasteboardTypes = ["public.rtf"]
            if hints.itemTypes.isEmpty { hints.itemTypes = ["richText"] }
        case "rtfd":
            hints.pasteboardTypes = ["com.apple.flat-rtfd", "com.apple.rtfd"]
            if hints.itemTypes.isEmpty { hints.itemTypes = ["richText"] }
        case "pdf":
            hints.pasteboardTypes = ["com.adobe.pdf"]
        default:
            break
        }

        // Tag matches (Important + user-created tags).
        var matchedTagIDs: [Int] = []
        if lowercased == "important" || lowercased == "重要" {
            matchedTagIDs.append(Self.importantTagID)
        }
        for tag in tags {
            let tagLower = tag.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !tagLower.isEmpty else { continue }
            let tagNoSpaces = Self.removingSpaces(tagLower)
            let isMatch = tagLower == lowercased || (noSpaces.count >= 2 && tagNoSpaces == noSpaces)
            if isMatch, !matchedTagIDs.contains(tag.id) {
                matchedTagIDs.append(tag.id)
            }
        }
        hints.matchingTagIDs = matchedTagIDs

        // Unambiguous single-token relative dates.
        func setDateInterval(of component: Calendar.Component, offset: Int = 0) {
            let targetDate: Date?
            if offset == 0 {
                targetDate = now
            } else {
                targetDate = calendar.date(byAdding: component, value: offset, to: now)
            }
            if let targetDate, let interval = calendar.dateInterval(of: component, for: targetDate) {
                hints.dateRange = SearchDateRange(
                    startTimestamp: Int64(interval.start.timeIntervalSince1970),
                    endTimestamp: Int64(interval.end.timeIntervalSince1970)
                )
            }
        }

        switch lowercased {
        case "today", "今天", "今日":
            setDateInterval(of: .day)
        case "yesterday", "昨天", "昨日":
            setDateInterval(of: .day, offset: -1)
        case "thisweek", "本周":
            setDateInterval(of: .weekOfYear)
        case "lastweek", "上周":
            setDateInterval(of: .weekOfYear, offset: -1)
        case "thismonth", "本月":
            setDateInterval(of: .month)
        case "lastmonth", "上月":
            setDateInterval(of: .month, offset: -1)
        case "今年":
            setDateInterval(of: .year)
        case "去年":
            setDateInterval(of: .year, offset: -1)
        default:
            break
        }

        return hints
    }

    // MARK: - Path & Metadata Helpers

    static func removingSpaces(_ text: String) -> String {
        guard text.contains(where: \.isWhitespace) else { return text }
        var result = String()
        result.reserveCapacity(text.utf8.count)
        for ch in text where !ch.isWhitespace {
            result.append(ch)
        }
        return result
    }

    /// Extracts the `.app` bundle stem from a macOS application path (e.g.
    /// `"/System/Library/CoreServices/Finder.app"` -> `"Finder"`).
    /// Returns `""` for non-bundle paths and pseudo-URLs such as `ios-sync://iphone`.
    static func appBundleName(from appPath: String) -> String {
        if appPath.hasPrefix("/"), appPath.hasSuffix(".app"), !appPath.utf8.contains(0x3A),
           let slash = appPath.lastIndex(of: "/") {
            let component = appPath[appPath.index(after: slash)...]
            return String(component.dropLast(4))
        }
        let trimmed = appPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("://") else { return "" }

        var end = trimmed.endIndex
        while end > trimmed.startIndex {
            let prev = trimmed.index(before: end)
            if trimmed[prev] == "/" {
                end = prev
            } else {
                break
            }
        }
        guard end > trimmed.startIndex else { return "" }

        let cleaned = trimmed[..<end]
        let component: Substring
        if let lastSlash = cleaned.lastIndex(of: "/") {
            component = cleaned[cleaned.index(after: lastSlash)...]
        } else {
            component = cleaned
        }

        guard component.count > 4 else { return "" }
        let suffixStart = component.index(component.endIndex, offsetBy: -4)
        guard component[suffixStart...].lowercased() == ".app" else { return "" }
        return String(component[..<suffixStart])
    }

    /// Splits a file-URL item's `searchText` into filenames, parent directory paths, and
    /// any trailing OCR / non-path lines so filename hits outrank parent-directory hits.
    static func splitFileSearchText(
        _ searchText: String,
        pasteboardType: String
    ) -> (fileNames: [String], parentPaths: [String], extraText: String) {
        guard pasteboardType == Self.fileURLPasteboardType, !searchText.isEmpty else {
            return ([], [], searchText)
        }
        // A copied file can store just the path or repeat its basename on the next line.
        if searchText.hasPrefix("/"), let last = searchText.unicodeScalars.last,
           !CharacterSet.whitespacesAndNewlines.contains(last) {
            let newline = searchText.firstIndex(where: \.isNewline)
            let path = String(searchText[..<(newline ?? searchText.endIndex)]) as NSString
            let name = path.lastPathComponent
            if !name.isEmpty, name != "/", let first = name.unicodeScalars.first,
               !CharacterSet.whitespacesAndNewlines.contains(first),
               newline.map({ searchText[$0] == "\n" && name.utf8.elementsEqual(searchText[searchText.index(after: $0)...].utf8) }) ?? true {
                let parent = path.deletingLastPathComponent
                return ([name], parent.isEmpty || parent == "/" ? [] : [parent], "")
            }
        }
        var names: [String] = []
        var seenNames: Set<String> = []
        var parents: [String] = []
        var seenParents: Set<String> = []
        var extraLines: [String] = []

        searchText.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { return }

            if line.hasPrefix("/") || line.hasPrefix("file://") || line.hasPrefix("~/") {
                let normalizedPath: String
                if line.hasPrefix("file://") {
                    if let url = URL(string: line), url.isFileURL {
                        normalizedPath = url.path
                    } else {
                        let stripped = String(line.dropFirst("file://".count))
                        normalizedPath = stripped.removingPercentEncoding ?? stripped
                    }
                } else {
                    normalizedPath = line
                }

                let nsPath = normalizedPath as NSString
                let name = nsPath.lastPathComponent
                if !name.isEmpty, name != "/", seenNames.insert(name.lowercased()).inserted {
                    names.append(name)
                }
                let parent = nsPath.deletingLastPathComponent
                if !parent.isEmpty, parent != "/", seenParents.insert(parent.lowercased()).inserted {
                    parents.append(parent)
                }
                return
            }

            if seenNames.contains(line.lowercased()) {
                return
            }
            extraLines.append(line)
        }

        return (names, parents, extraLines.joined(separator: "\n"))
    }

    /// Extracts deduplicated filenames from a file-URL item's `searchText`.
    static func fileNames(from searchText: String, pasteboardType: String) -> [String] {
        splitFileSearchText(searchText, pasteboardType: pasteboardType).fileNames
    }
}
