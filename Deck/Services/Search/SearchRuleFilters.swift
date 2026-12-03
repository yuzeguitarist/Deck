// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Search rule filters (rule selection triggered by "/").

import AppKit
import Foundation

// MARK: - Rule token characters

/// Characters used to persist rule tokens in `DeckViewModel.query`.
/// Notes:
/// - Uses the Unicode Private Use Area; normal input methods do not produce it.
/// - The UI renders it as an NSTextAttachment (colored pill).
enum SearchRuleToken {
    static let app: Character = "\u{E000}"
    static let date: Character = "\u{E001}"
    static let type: Character = "\u{E002}"
    static let lang: Character = "\u{E003}"
    static let size: Character = "\u{E004}"
    /// Rule prefix marker: only prefixes inserted via the "/" trigger are parsed.
    /// Uses zero-width characters so visible input is unaffected.
    static let marker: Character = "\u{2063}"
}

// MARK: - Rule kinds / values

enum SearchRuleKind: Identifiable, Equatable, CaseIterable {
    case date
    case dateExclude
    case app
    case appExclude
    case type
    case typeExclude
    case lang
    case langExclude
    case size
    case sizeExclude

    // Order: first half without "-", second half with "-".
    static var allCases: [SearchRuleKind] { [.date, .app, .type, .lang, .size, .dateExclude, .appExclude, .typeExclude, .langExclude, .sizeExclude] }

    var id: String {
        switch self {
        case .date: return "date"
        case .dateExclude: return "date_exclude"
        case .app: return "app"
        case .appExclude: return "app_exclude"
        case .type: return "type"
        case .typeExclude: return "type_exclude"
        case .lang: return "lang"
        case .langExclude: return "lang_exclude"
        case .size: return "size"
        case .sizeExclude: return "size_exclude"
        }
    }

    init?(token: Character) {
        switch token {
        case SearchRuleToken.date: self = .date
        case SearchRuleToken.app: self = .app
        case SearchRuleToken.type: self = .type
        case SearchRuleToken.lang: self = .lang
        case SearchRuleToken.size: self = .size
        default: return nil
        }
    }

    var token: Character {
        switch self {
        case .date, .dateExclude:
            return SearchRuleToken.date
        case .app, .appExclude:
            return SearchRuleToken.app
        case .type, .typeExclude:
            return SearchRuleToken.type
        case .lang, .langExclude:
            return SearchRuleToken.lang
        case .size, .sizeExclude:
            return SearchRuleToken.size
        }
    }

    var tokenText: String {
        switch self {
        case .date: return "date:"
        case .dateExclude: return "-date:"
        case .app: return "app:"
        case .appExclude: return "-app:"
        case .type: return "type:"
        case .typeExclude: return "-type:"
        case .lang: return "lang:"
        case .langExclude: return "-lang:"
        case .size: return "len:"
        case .sizeExclude: return "-len:"
        }
    }

    var matchingTokenTexts: [String] {
        switch self {
        case .size:
            return ["len:", "size:"]
        case .sizeExclude:
            return ["-len:", "-size:"]
        default:
            return [tokenText]
        }
    }

    var shortDescription: String {
        switch self {
        case .date:
            return String(localized: "search_rule.short.date", comment: "Rule list short description for date")
        case .dateExclude:
            return String(localized: "search_rule.short.not_date", comment: "Rule list short description for exclude date")
        case .app:
            return String(localized: "search_rule.short.app", comment: "Rule list short description for app")
        case .appExclude:
            return String(localized: "search_rule.short.not_app", comment: "Rule list short description for exclude app")
        case .type:
            return String(localized: "search_rule.short.type", comment: "Rule list short description for type")
        case .typeExclude:
            return String(localized: "search_rule.short.not_type", comment: "Rule list short description for exclude type")
        case .lang:
            return String(localized: "search_rule.short.lang", comment: "Rule list short description for lang")
        case .langExclude:
            return String(localized: "search_rule.short.not_lang", comment: "Rule list short description for exclude lang")
        case .size:
            return String(localized: "search_rule.short.size", comment: "Rule list short description for size")
        case .sizeExclude:
            return String(localized: "search_rule.short.not_size", comment: "Rule list short description for exclude size")
        }
    }

    /// One-line hint shown after a rule is selected (explains implicit rules in a single line).
    var hintLine: String {
        switch self {
        case .date:
            return String(
                localized: "search_rule.hint.date",
                defaultValue: "例如：today / yesterday / last week / 2026-02-24",
                comment: "Hint line for date rule"
            )
        case .dateExclude:
            return String(
                localized: "search_rule.hint.not_date",
                defaultValue: "例如：-date:today / -date:yesterday / -date:last week / -date:2026-02-24",
                comment: "Hint line for exclude date rule"
            )
        case .app:
            return String(localized: "search_rule.hint.app", comment: "Hint line for app rule")
        case .appExclude:
            return String(localized: "search_rule.hint.not_app", comment: "Hint line for exclude app rule")
        case .type:
            return String(localized: "search_rule.hint.type", comment: "Hint line for type rule")
        case .typeExclude:
            return String(localized: "search_rule.hint.not_type", comment: "Hint line for exclude type rule")
        case .lang:
            return String(localized: "search_rule.hint.lang", comment: "Hint line for lang rule")
        case .langExclude:
            return String(localized: "search_rule.hint.not_lang", comment: "Hint line for exclude lang rule")
        case .size:
            return String(localized: "search_rule.hint.size", comment: "Hint line for size rule")
        case .sizeExclude:
            return String(localized: "search_rule.hint.not_size", comment: "Hint line for exclude size rule")
        }
    }

    var helpText: String {
        switch self {
        case .date:
            return String(
                localized: "search_rule.help.date",
                defaultValue: """
支持：
• 指定日期：YYYY-MM-DD / YY-MM-DD（也支持 YYYY/MM/DD、YYYY.MM.DD）
• 相对日期：today、yesterday、this week、last week、this month、last month
• 最近 N 天/周：last 7 days、last 2 weeks

可用「+」组合多个条件，例如：date:today+last week
""",
                comment: "Help text for date rule"
            )
        case .dateExclude:
            return String(
                localized: "search_rule.help.not_date",
                defaultValue: """
支持：
• 指定日期：-date:YYYY-MM-DD / -date:YY-MM-DD（也支持 YYYY/MM/DD、YYYY.MM.DD）
• 相对日期：-date:today、-date:yesterday、-date:this week、-date:last week
• 最近 N 天/周：-date:last 7 days、-date:last 2 weeks

可用「+」组合多个条件，例如：-date:today+-date:last week
""",
                comment: "Help text for exclude date rule"
            )
        case .app:
            return String(localized: "search_rule.help.app", comment: "Help text for app rule")
        case .appExclude:
            return String(localized: "search_rule.help.not_app", comment: "Help text for exclude app rule")
        case .type:
            return String(localized: "search_rule.help.type", comment: "Help text for type rule")
        case .typeExclude:
            return String(localized: "search_rule.help.not_type", comment: "Help text for exclude type rule")
        case .lang:
            return String(localized: "search_rule.help.lang", comment: "Help text for lang rule")
        case .langExclude:
            return String(localized: "search_rule.help.not_lang", comment: "Help text for exclude lang rule")
        case .size:
            return String(localized: "search_rule.help.size", comment: "Help text for size rule")
        case .sizeExclude:
            return String(localized: "search_rule.help.not_size", comment: "Help text for exclude size rule")
        }
    }

    var pillColor: NSColor {
        switch baseKind {
        case .date: return .systemYellow
        case .app: return .systemGreen
        case .type: return .systemPurple
        case .lang: return .systemBlue
        case .size: return .systemOrange
        default: return .systemPurple
        }
    }

    private var baseKind: SearchRuleKind {
        switch self {
        case .date, .dateExclude:
            return .date
        case .app, .appExclude:
            return .app
        case .type, .typeExclude:
            return .type
        case .lang, .langExclude:
            return .lang
        case .size, .sizeExclude:
            return .size
        }
    }
}

enum SearchRuleCompareOp: String, Equatable {
    case greaterThan = ">"
    case lessThan = "<"
    case equals = "="
}

struct SearchRuleSizeFilter: Equatable {
    let op: SearchRuleCompareOp
    let value: Int
}

private struct LanguageCacheInput: Sendable {
    let key: String
    let signature: Int
    let itemType: ClipItemType
    let searchText: String
    let maxLength: Int
}

private final class LanguageCacheEntry: NSObject {
    let language: SmartTextService.CodeLanguage?
    let timestamp: TimeInterval
    let signature: Int

    init(language: SmartTextService.CodeLanguage?, timestamp: TimeInterval, signature: Int) {
        self.language = language
        self.timestamp = timestamp
        self.signature = signature
    }
}

enum SearchRuleContentType: String, CaseIterable, Identifiable {
    case image
    case code
    case text
    case url
    case file
    case color
    /// Records received via LAN sharing and saved on this Mac (maps to `received_from_lan`).
    case lan

    var id: String { rawValue }
}

struct SearchRuleFilters: Equatable {
    private static let languageCacheTTL: TimeInterval = 24 * 60 * 60
    private static let languageCache: NSCache<NSString, LanguageCacheEntry> = {
        let cache = NSCache<NSString, LanguageCacheEntry>()
        cache.countLimit = 10000
        return cache
    }()

    var appNames: [String] = []
    var appNamesExclude: [String] = []
    var dateIntervals: [DateInterval] = []
    var dateIntervalsExclude: [DateInterval] = []
    var includeTypes: Set<SearchRuleContentType> = []
    var excludeTypes: Set<SearchRuleContentType> = []
    var includeLanguages: Set<SmartTextService.CodeLanguage> = []
    var excludeLanguages: Set<SmartTextService.CodeLanguage> = []
    var sizeFilters: [SearchRuleSizeFilter] = []
    var sizeFiltersExclude: [SearchRuleSizeFilter] = []

    static func clearLanguageCache() {
        languageCache.removeAllObjects()
    }

    var isEmpty: Bool {
        appNames.isEmpty &&
        appNamesExclude.isEmpty &&
        dateIntervals.isEmpty &&
        dateIntervalsExclude.isEmpty &&
        includeTypes.isEmpty &&
        excludeTypes.isEmpty &&
        includeLanguages.isEmpty &&
        excludeLanguages.isEmpty &&
        sizeFilters.isEmpty &&
        sizeFiltersExclude.isEmpty
    }

    /// Whether a "post-fetch in-memory filter" is required.
    var requiresInMemoryFiltering: Bool {
        hasLanguageFilters
    }

    var hasLanguageFilters: Bool {
        !includeLanguages.isEmpty || !excludeLanguages.isEmpty
    }

    mutating func merge(with other: SearchRuleFilters) {
        appNames = Self.mergedStrings(appNames, other.appNames)
        appNamesExclude = Self.mergedStrings(appNamesExclude, other.appNamesExclude)
        dateIntervals = Self.mergedIntervals(dateIntervals, other.dateIntervals)
        dateIntervalsExclude = Self.mergedIntervals(dateIntervalsExclude, other.dateIntervalsExclude)
        includeTypes.formUnion(other.includeTypes)
        excludeTypes.formUnion(other.excludeTypes)
        includeLanguages.formUnion(other.includeLanguages)
        excludeLanguages.formUnion(other.excludeLanguages)
        sizeFilters = Self.mergedSizeFilters(sizeFilters, other.sizeFilters)
        sizeFiltersExclude = Self.mergedSizeFilters(sizeFiltersExclude, other.sizeFiltersExclude)
    }

    func merged(with other: SearchRuleFilters) -> SearchRuleFilters {
        var merged = self
        merged.merge(with: other)
        return merged
    }

    private static func mergedStrings(_ lhs: [String], _ rhs: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(lhs.count + rhs.count)
        for value in lhs + rhs {
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalized.isEmpty else { continue }
            if seen.insert(normalized.lowercased()).inserted {
                result.append(normalized)
            }
        }
        return result
    }

    private static func mergedIntervals(_ lhs: [DateInterval], _ rhs: [DateInterval]) -> [DateInterval] {
        var result = lhs
        for interval in rhs where !result.contains(interval) {
            result.append(interval)
        }
        return result
    }

    private static func mergedSizeFilters(_ lhs: [SearchRuleSizeFilter], _ rhs: [SearchRuleSizeFilter]) -> [SearchRuleSizeFilter] {
        var result = lhs
        for filter in rhs where !result.contains(filter) {
            result.append(filter)
        }
        return result
    }
}

struct ParsedSearchQuery: Equatable {
    var keyword: String
    var ruleFilters: SearchRuleFilters
}

// MARK: - Parser

enum SearchRuleParser {
    /// Parses a query containing rule prefixes (app:/date:/type:/lang:/len:, and -app:/-date:/-type:/-lang:/-len:).
    ///
    /// Rules:
    /// - A prefix must be at line start or after whitespace
    /// - The first non-whitespace run after the prefix is the rule value (up to whitespace)
    /// - Rule prefixes and values never enter the keyword
    /// - Other plain text goes into the keyword
    static func parse(_ query: String) -> ParsedSearchQuery {
        var filters = SearchRuleFilters()
        var keywordChars: [Character] = []

        let chars = Array(query)
        var i = 0
        while i < chars.count {
            if chars[i] == SearchRuleToken.marker {
                if let match = matchPrefix(at: i + 1, in: chars, requiresBoundary: false) {
                    let kind = match.kind
                    let prefixLen = match.length
                    var j = i + 1 + prefixLen

                    // Allow whitespace after the prefix (users often press space after the UI inserts it, then type the value)
                    while j < chars.count, chars[j].isWhitespace {
                        j += 1
                    }

                    let parsed = parseRuleValue(from: chars, start: j)
                    var value = parsed.value
                    var endIndex = parsed.endIndex

                    if kind == .date || kind == .dateExclude {
                        let extended = extendDateRuleValueIfNeeded(initial: value, from: chars, endIndex: endIndex)
                        value = extended.value
                        endIndex = extended.endIndex
                    }

                    apply(kind: kind, value: value, filters: &filters)
                    i = endIndex
                    continue
                }

                // No rule prefix matched; ignore the marker
                i += 1
                continue
            }

            keywordChars.append(chars[i])
            i += 1
        }

        let keyword = String(keywordChars).trimmingCharacters(in: .whitespacesAndNewlines)
        return ParsedSearchQuery(keyword: keyword, ruleFilters: filters)
    }

    /// AI search input parsing:
    /// 1) First support existing marker tokens (inserted by the UI)
    /// 2) Then parse rules in plain text such as `/app:` `/date:` `/-type:`
    static func parseForAISearchText(_ query: String) -> ParsedSearchQuery {
        let markerParsed = parse(query)
        let slashParsed = parseSlashRules(markerParsed.keyword)
        return ParsedSearchQuery(
            keyword: slashParsed.keyword,
            ruleFilters: markerParsed.ruleFilters.merged(with: slashParsed.ruleFilters)
        )
    }

    /// Reused by AI structured-rule assembly: converts a single kind/value into filters.
    static func filters(for kind: SearchRuleKind, value: String) -> SearchRuleFilters {
        var filters = SearchRuleFilters()
        apply(kind: kind, value: value, filters: &filters)
        return filters
    }

    private static func parseSlashRules(_ query: String) -> ParsedSearchQuery {
        var filters = SearchRuleFilters()
        var keywordChars: [Character] = []

        let chars = Array(query)
        var i = 0
        while i < chars.count {
            let hasBoundary = (i == 0 || chars[i - 1].isWhitespace)
            if chars[i] == "/", hasBoundary,
               let match = matchPrefix(at: i + 1, in: chars, requiresBoundary: false) {
                let kind = match.kind
                let prefixLen = match.length
                var j = i + 1 + prefixLen

                while j < chars.count, chars[j].isWhitespace {
                    j += 1
                }

                let parsed = parseRuleValue(from: chars, start: j)
                var value = parsed.value
                var endIndex = parsed.endIndex

                if kind == .date || kind == .dateExclude {
                    let extended = extendDateRuleValueIfNeeded(
                        initial: value,
                        from: chars,
                        endIndex: endIndex,
                        stopAtSlashRule: true
                    )
                    value = extended.value
                    endIndex = extended.endIndex
                }

                apply(kind: kind, value: value, filters: &filters)
                i = endIndex
                continue
            }

            keywordChars.append(chars[i])
            i += 1
        }

        let keyword = String(keywordChars).trimmingCharacters(in: .whitespacesAndNewlines)
        return ParsedSearchQuery(keyword: keyword, ruleFilters: filters)
    }

    private static func matchPrefix(at index: Int, in chars: [Character], requiresBoundary: Bool = true) -> (kind: SearchRuleKind, length: Int)? {
        if requiresBoundary, index > 0, !chars[index - 1].isWhitespace { return nil }
        for kind in SearchRuleKind.allCases {
            for tokenText in kind.matchingTokenTexts {
                let prefix = Array(tokenText)
                guard index + prefix.count <= chars.count else { continue }
                if Array(chars[index..<(index + prefix.count)]) == prefix {
                    return (kind, prefix.count)
                }
            }
        }
        return nil
    }

    private static func apply(kind: SearchRuleKind, value: String, filters: inout SearchRuleFilters) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        switch kind {
        case .app:
            filters.appNames = parseAppNames(trimmed)
        case .appExclude:
            filters.appNamesExclude = parseAppNames(trimmed)
        case .date:
            filters.dateIntervals = parseDateIntervals(trimmed)
        case .dateExclude:
            filters.dateIntervalsExclude = parseDateIntervals(trimmed)
        case .type:
            let types = parseContentTypes(trimmed)
            if !types.isEmpty {
                filters.includeTypes.formUnion(types)
            }
        case .typeExclude:
            let types = parseContentTypes(trimmed)
            if !types.isEmpty {
                filters.excludeTypes.formUnion(types)
            }
        case .lang:
            let langs = parseLanguages(trimmed)
            if !langs.isEmpty {
                filters.includeLanguages.formUnion(langs)
            }
        case .langExclude:
            let langs = parseLanguages(trimmed)
            if !langs.isEmpty {
                filters.excludeLanguages.formUnion(langs)
            }
        case .size:
            if let sizeFilter = parseSizeFilter(trimmed) {
                filters.sizeFilters.append(sizeFilter)
            }
        case .sizeExclude:
            if let sizeFilter = parseSizeFilter(trimmed) {
                filters.sizeFiltersExclude.append(sizeFilter)
            }
        }
    }

    private static func parseRuleValue(from chars: [Character], start: Int) -> (value: String, endIndex: Int) {
        var valueChars: [Character] = []
        var j = start
        var inQuotes = false
        while j < chars.count {
            let c = chars[j]
            if c == "\"" {
                inQuotes.toggle()
                j += 1
                continue
            }
            if !inQuotes, c.isWhitespace { break }
            valueChars.append(c)
            j += 1
        }
        return (String(valueChars), j)
    }

    private static func extendDateRuleValueIfNeeded(
        initial: String,
        from chars: [Character],
        endIndex: Int,
        stopAtSlashRule: Bool = false
    ) -> (value: String, endIndex: Int) {
        let trimmed = initial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (initial, endIndex) }

        var tokens: [String] = [trimmed]
        var endIndexes: [Int] = [endIndex]

        var cursor = endIndex
        // Try to read up to 2 extra tokens (e.g. "last week" / "last 7 days").
        for _ in 0..<2 {
            var k = cursor
            while k < chars.count, chars[k].isWhitespace { k += 1 }
            guard k < chars.count else { break }

            // Stop at next rule marker.
            if chars[k] == SearchRuleToken.marker { break }
            if stopAtSlashRule,
               chars[k] == "/",
               (k == 0 || chars[k - 1].isWhitespace),
               matchPrefix(at: k + 1, in: chars, requiresBoundary: false) != nil {
                break
            }

            let next = parseRuleValue(from: chars, start: k)
            let nextTrimmed = next.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !nextTrimmed.isEmpty else { break }

            tokens.append(nextTrimmed)
            endIndexes.append(next.endIndex)
            cursor = next.endIndex
        }

        // Prefer the longest parseable candidate; fallback to initial.
        for count in stride(from: tokens.count, to: 0, by: -1) {
            let candidate = tokens.prefix(count).joined(separator: " ")
            if !parseDateIntervals(candidate).isEmpty {
                return (candidate, endIndexes[count - 1])
            }
        }

        return (initial, endIndex)
    }

    private static func parseAppNames(_ value: String) -> [String] {
        value
            .split(separator: "+")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func parseDateIntervals(_ value: String) -> [DateInterval] {
        value
            .split(separator: "+")
            .compactMap { part -> DateInterval? in
                let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                return parseDateInterval(trimmed)
            }
    }

    private static func parseContentTypes(_ value: String) -> [SearchRuleContentType] {
        let normalized = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "|", with: "+")
        return normalized.split(separator: "+").compactMap { part in
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return SearchRuleContentType(rawValue: trimmed.lowercased())
        }
    }

    private static func parseLanguages(_ value: String) -> [SmartTextService.CodeLanguage] {
        let normalized = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "|", with: "+")
        return normalized.split(separator: "+").compactMap { part in
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return parseLanguageToken(trimmed.lowercased())
        }
    }

    private static func parseLanguageToken(_ token: String) -> SmartTextService.CodeLanguage? {
        switch token {
        case "swift": return .swift
        case "python", "py": return .python
        case "javascript", "js": return .javascript
        case "typescript", "ts": return .typescript
        case "java": return .java
        case "c#", "csharp", "cs": return .csharp
        case "c++", "cpp", "cxx": return .cpp
        case "go", "golang": return .go
        case "rust": return .rust
        case "ruby", "rb": return .ruby
        case "php": return .php
        case "html": return .html
        case "css": return .css
        case "sql": return .sql
        case "shell", "bash", "zsh", "sh": return .shell
        case "json": return .json
        case "xml": return .xml
        case "yaml", "yml": return .yaml
        case "markdown", "md": return .markdown
        case "code", "unknown": return .unknown
        default:
            for language in SmartTextService.CodeLanguage.allCases {
                if language.rawValue.lowercased() == token {
                    return language
                }
            }
            return nil
        }
    }

    private static func parseSizeFilter(_ value: String) -> SearchRuleSizeFilter? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var op: SearchRuleCompareOp = .equals
        var startIndex = trimmed.startIndex
        if let first = trimmed.first, let parsedOp = SearchRuleCompareOp(rawValue: String(first)) {
            op = parsedOp
            startIndex = trimmed.index(after: startIndex)
        }

        let body = trimmed[startIndex...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }

        var digits = ""
        var rest = ""
        for ch in body {
            if ch.isNumber && rest.isEmpty {
                digits.append(ch)
            } else {
                rest.append(ch)
            }
        }

        guard !digits.isEmpty, let valueInt = Int(digits) else { return nil }

        let trailing = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trailing.isEmpty else { return nil }

        return SearchRuleSizeFilter(op: op, value: valueInt)
    }

    /// Parses absolute and relative dates.
    ///
    /// Supports:
    /// - Explicit dates: YY-MM-DD / YYYY-MM-DD (also YYYY/MM/DD, YYYY.MM.DD)
    /// - Relative dates: today, yesterday, tomorrow, this week, last week, this month, last month, this year, last year
    /// - Last N days/weeks: last 7 days, last 2 weeks (computed as the most recent N×7 days)
    static func parseDateInterval(_ value: String, now: Date = Date(), calendar: Calendar = .current) -> DateInterval? {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }

        let token = normalizeRelativeDateToken(raw)
        if let interval = parseRelativeDateInterval(token, now: now, calendar: calendar) {
            return interval
        }

        if let interval = parseExplicitDateInterval(raw, calendar: calendar) {
            return interval
        }

        return nil
    }

    private static func normalizeRelativeDateToken(_ raw: String) -> String {
        var s = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        s = s.replacingOccurrences(of: "_", with: " ")

        // Support "last-week" / "this-week" while keeping "2026-02-24" intact.
        if s.rangeOfCharacter(from: .letters) != nil {
            s = s.replacingOccurrences(of: "-", with: " ")
        }

        return s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func parseRelativeDateInterval(_ token: String, now: Date, calendar: Calendar) -> DateInterval? {
        func interval(of component: Calendar.Component, for date: Date) -> DateInterval? {
            calendar.dateInterval(of: component, for: date)
        }

        switch token {
        case "today", "今天", "今日":
            return interval(of: .day, for: now)
        case "yesterday", "昨天", "昨日":
            guard let d = calendar.date(byAdding: .day, value: -1, to: now) else { return nil }
            return interval(of: .day, for: d)
        case "tomorrow", "明天":
            guard let d = calendar.date(byAdding: .day, value: 1, to: now) else { return nil }
            return interval(of: .day, for: d)
        case "this week", "本周":
            return interval(of: .weekOfYear, for: now)
        case "last week", "previous week", "上周":
            guard let d = calendar.date(byAdding: .weekOfYear, value: -1, to: now) else { return nil }
            return interval(of: .weekOfYear, for: d)
        case "this month", "本月":
            return interval(of: .month, for: now)
        case "last month", "previous month", "上月":
            guard let d = calendar.date(byAdding: .month, value: -1, to: now) else { return nil }
            return interval(of: .month, for: d)
        case "this year", "今年":
            return interval(of: .year, for: now)
        case "last year", "previous year", "去年":
            guard let d = calendar.date(byAdding: .year, value: -1, to: now) else { return nil }
            return interval(of: .year, for: d)
        default:
            break
        }

        // Patterns: "last 7 days", "past 2 weeks"
        let parts = token.split(separator: " ")
        guard parts.count == 3 else { return nil }

        let head = parts[0]
        guard head == "last" || head == "past" else { return nil }

        guard let n = Int(parts[1]), n > 0, n < 10_000 else { return nil }
        let unit = parts[2]

        let startOfToday = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 1, to: startOfToday) else { return nil }

        if unit.hasPrefix("day") {
            guard let start = calendar.date(byAdding: .day, value: -(n - 1), to: startOfToday) else { return nil }
            return DateInterval(start: start, end: end)
        }

        if unit.hasPrefix("week") {
            let days = n * 7
            guard let start = calendar.date(byAdding: .day, value: -(days - 1), to: startOfToday) else { return nil }
            return DateInterval(start: start, end: end)
        }

        return nil
    }

    private static func parseExplicitDateInterval(_ raw: String, calendar: Calendar) -> DateInterval? {
        // Accept "YYYY-MM-DD" / "YY-MM-DD" / "YYYY/MM/DD" / "YYYY.MM.DD"
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(whereSeparator: { $0 == "-" || $0 == "/" || $0 == "." })
        guard parts.count == 3 else { return nil }

        let yearStr = String(parts[0])
        let monthStr = String(parts[1])
        let dayStr = String(parts[2])

        guard let month = Int(monthStr), let day = Int(dayStr) else { return nil }
        guard let y = Int(yearStr) else { return nil }

        let year: Int
        if yearStr.count == 2 {
            year = 2000 + y
        } else if yearStr.count == 4 {
            year = y
        } else {
            year = y < 100 ? 2000 + y : y
        }

        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day

        guard let date = calendar.date(from: comps) else { return nil }
        let start = calendar.startOfDay(for: date)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return nil }

        return DateInterval(start: start, end: end)
    }

    /// Query normalization for app rules:
    /// - `+` no longer stands for a space (`+` means multi-select)
    /// - Spaces may be omitted (GoogleChrome)
    static func normalizeAppQuery(_ raw: String) -> (withSpaces: String, noSpaces: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let withSpaces = trimmed.lowercased()
        let noSpaces = withSpaces.replacingOccurrences(of: " ", with: "")
        return (withSpaces, noSpaces)
    }

    static func normalizeAppName(_ raw: String) -> (withSpaces: String, noSpaces: String) {
        let withSpaces = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let noSpaces = withSpaces.replacingOccurrences(of: " ", with: "")
        return (withSpaces, noSpaces)
    }
}

// MARK: - Apply filters to ClipboardItem

extension SearchRuleFilters {
    func apply(to items: [ClipboardItem]) -> [ClipboardItem] {
        var filtered = items.filter { matchesWithoutLanguage($0) }
        if hasLanguageFilters {
            filtered = filtered.filter { matchesLanguage($0) }
        }
        return applySizePreference(to: filtered)
    }

    func matches(_ item: ClipboardItem) -> Bool {
        if !matchesWithoutLanguage(item) { return false }
        return matchesLanguage(item)
    }

    /// Returns the candidates that actually need language detection.
    ///
    /// Language rules usually appear together with type / app / date / size rules. Applying those cheap
    /// filters first avoids running `detectCodeLanguage` on entries that will be filtered out anyway.
    func languageDetectionCandidates(from items: [ClipboardItem]) -> [ClipboardItem] {
        guard hasLanguageFilters else { return [] }
        return items.filter { item in
            Self.isLanguageDetectable(item.itemType) && matchesWithoutLanguage(item)
        }
    }

    private func matchesWithoutLanguage(_ item: ClipboardItem) -> Bool {
        let itemDate = Date(timeIntervalSince1970: TimeInterval(item.timestamp))
        if !dateIntervals.isEmpty {
            let inAny = dateIntervals.contains { interval in
                itemDate >= interval.start && itemDate < interval.end
            }
            if !inAny { return false }
        }

        if !dateIntervalsExclude.isEmpty {
            let inAny = dateIntervalsExclude.contains { interval in
                itemDate >= interval.start && itemDate < interval.end
            }
            if inAny { return false }
        }

        if !appNames.isEmpty {
            let target = SearchRuleParser.normalizeAppName(item.appName)
            let matches = appNames.contains { name in
                let query = SearchRuleParser.normalizeAppQuery(name)
                return (
                    target.withSpaces == query.withSpaces ||
                    target.noSpaces == query.noSpaces ||
                    target.withSpaces.contains(query.withSpaces) ||
                    target.noSpaces.contains(query.noSpaces)
                )
            }
            if !matches { return false }
        }

        if !appNamesExclude.isEmpty {
            let target = SearchRuleParser.normalizeAppName(item.appName)
            let matches = appNamesExclude.contains { name in
                let query = SearchRuleParser.normalizeAppQuery(name)
                return (
                    target.withSpaces == query.withSpaces ||
                    target.noSpaces == query.noSpaces ||
                    target.withSpaces.contains(query.withSpaces) ||
                    target.noSpaces.contains(query.noSpaces)
                )
            }
            if matches { return false }
        }

        if !includeTypes.isEmpty {
            if !matchesAnyType(item, types: includeTypes) {
                return false
            }
        }

        if !excludeTypes.isEmpty {
            if matchesAnyType(item, types: excludeTypes) {
                return false
            }
        }

        if !sizeFilters.isEmpty {
            if !matchesSizeInclude(item) {
                return false
            }
        }

        if !sizeFiltersExclude.isEmpty {
            if matchesSizeExclude(item) {
                return false
            }
        }

        return true
    }

    private func matchesLanguage(_ item: ClipboardItem) -> Bool {
        if includeLanguages.isEmpty && excludeLanguages.isEmpty { return true }

        if !includeLanguages.isEmpty {
            guard let language = detectedLanguage(for: item) else { return false }
            if !includeLanguages.contains(language) { return false }
            if !excludeLanguages.isEmpty, excludeLanguages.contains(language) { return false }
            return true
        }

        if !excludeLanguages.isEmpty {
            if let language = detectedLanguage(for: item), excludeLanguages.contains(language) {
                return false
            }
        }

        return true
    }

    private func matchesAnyType(_ item: ClipboardItem, types: Set<SearchRuleContentType>) -> Bool {
        for t in types {
            if matchesType(item, type: t) {
                return true
            }
        }
        return false
    }

    private func matchesType(_ item: ClipboardItem, type: SearchRuleContentType) -> Bool {
        switch type {
        case .image:
            return item.itemType == .image
        case .code:
            return item.itemType == .code
        case .text:
            return item.itemType == .text || item.itemType == .richText
        case .url:
            return item.itemType == .url
        case .file:
            return item.itemType == .file
        case .color:
            return item.itemType == .color
        case .lan:
            return item.receivedFromLAN
        }
    }

    private func detectedLanguage(for item: ClipboardItem) -> SmartTextService.CodeLanguage? {
        guard Self.isLanguageDetectable(item.itemType) else { return nil }

        let key = Self.languageCacheKey(for: item) as NSString
        let signature = Self.languageSignature(for: item)
        let now = Date().timeIntervalSince1970
        if let entry = Self.languageCache.object(forKey: key) {
            if entry.signature == signature, now - entry.timestamp <= Self.languageCacheTTL {
                return entry.language
            }
            Self.languageCache.removeObject(forKey: key)
        }

        // Avoid triggering SmartTextService.analyze(); only language detection is needed here
        let text = item.searchText
        let maxLength = Const.maxSmartAnalysisLength
        let sample: String
        if (text as NSString).length > maxLength {
            sample = String(text.prefix(maxLength))
        } else {
            sample = text
        }
        let detected = SmartTextService.shared.detectCodeLanguage(in: sample) ??
            (item.itemType == .code ? .unknown : nil)
        Self.languageCache.setObject(
            LanguageCacheEntry(language: detected, timestamp: now, signature: signature),
            forKey: key
        )
        return detected
    }

    private func matchesSizeInclude(_ item: ClipboardItem) -> Bool {
        let targetFilters = sizeFilters.filter { isTarget(item, for: $0) }
        if targetFilters.isEmpty { return true }
        return targetFilters.contains { sizeMatches(item, filter: $0) }
    }

    private func matchesSizeExclude(_ item: ClipboardItem) -> Bool {
        let targetFilters = sizeFiltersExclude.filter { isTarget(item, for: $0) }
        if targetFilters.isEmpty { return false }
        return targetFilters.contains { sizeMatches(item, filter: $0) }
    }

    private func applySizePreference(to items: [ClipboardItem]) -> [ClipboardItem] {
        guard !sizeFilters.isEmpty else { return items }
        var preferred: [ClipboardItem] = []
        var rest: [ClipboardItem] = []
        preferred.reserveCapacity(items.count)
        rest.reserveCapacity(items.count)

        for item in items {
            if isPreferredSizeTarget(item) {
                preferred.append(item)
            } else {
                rest.append(item)
            }
        }

        guard !rest.isEmpty else { return items }
        preferred.append(contentsOf: rest)
        return preferred
    }

    private func isPreferredSizeTarget(_ item: ClipboardItem) -> Bool {
        for filter in sizeFilters {
            if isTarget(item, for: filter) {
                return true
            }
        }
        return false
    }

    private func isTarget(_ item: ClipboardItem, for filter: SearchRuleSizeFilter) -> Bool {
        return isTextLike(item)
    }

    private func isTextLike(_ item: ClipboardItem) -> Bool {
        Self.isTextLike(item.itemType)
    }

    private static func isLanguageDetectable(_ itemType: ClipItemType) -> Bool {
        switch itemType {
        case .text, .richText, .code:
            return true
        default:
            return false
        }
    }

    private static func isTextLike(_ itemType: ClipItemType) -> Bool {
        switch itemType {
        case .text, .richText, .code, .url, .color:
            return true
        default:
            return false
        }
    }

    private static func languageCacheKey(for item: ClipboardItem) -> String {
        item.uniqueId
    }

    private static func languageSignature(for item: ClipboardItem) -> Int {
        var hasher = Hasher()
        hasher.combine(item.contentLength)
        hasher.combine(item.itemType.rawValue)
        hasher.combine(item.searchText.prefix(64))
        hasher.combine((item.searchText as NSString).length)
        return hasher.finalize()
    }

    @MainActor
    static func warmLanguageCache(items: [ClipboardItem], limit: Int = 200) {
        // Fire-and-forget wrapper (kept for API compatibility).
        Task { @MainActor in
            await prepareLanguageCache(items: items, limit: limit)
        }
    }

    /// Precomputes language detection results so the search filter stage (especially on the main thread) does not repeatedly call SmartTextService.detectCodeLanguage.
    ///
    /// - Note: runs language detection on a background thread and writes the results to NSCache when done.
    @MainActor
    static func prepareLanguageCache(items: [ClipboardItem], limit: Int = 200) async {
        guard limit > 0 else { return }

        var inputs: [LanguageCacheInput] = []
        inputs.reserveCapacity(min(limit, items.count))

        let maxLength = Const.maxSmartAnalysisLength
        let now = Date().timeIntervalSince1970
        let ttl = Self.languageCacheTTL

        for item in items {
            guard inputs.count < limit else { break }

            let itemType = item.itemType
            guard isLanguageDetectable(itemType) else { continue }

            let key = languageCacheKey(for: item)
            let signature = languageSignature(for: item)

            if let entry = languageCache.object(forKey: key as NSString),
               entry.signature == signature,
               now - entry.timestamp <= ttl {
                continue
            }

            inputs.append(
                LanguageCacheInput(
                    key: key,
                    signature: signature,
                    itemType: itemType,
                    searchText: item.searchText,
                    maxLength: maxLength
                )
            )
        }

        guard !inputs.isEmpty else { return }

        let results = await Task.detached(priority: .utility) { () -> [(key: String, language: SmartTextService.CodeLanguage?, signature: Int)] in
            let maxConcurrency = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount))

            // Small batches: avoid extra task-group overhead.
            if maxConcurrency <= 1 || inputs.count < 64 {
                var out: [(key: String, language: SmartTextService.CodeLanguage?, signature: Int)] = []
                out.reserveCapacity(inputs.count)
                for input in inputs {
                    if Task.isCancelled { break }

                    let sample: String
                    if (input.searchText as NSString).length > input.maxLength {
                        sample = String(input.searchText.prefix(input.maxLength))
                    } else {
                        sample = input.searchText
                    }

                    let detected = SmartTextService.shared.detectCodeLanguage(in: sample) ??
                        (input.itemType == .code ? .unknown : nil)
                    out.append((key: input.key, language: detected, signature: input.signature))
                }
                return out
            }

            // Parallel detection (chunked).
            let chunkSize = max(1, (inputs.count + maxConcurrency - 1) / maxConcurrency)
            return await withTaskGroup(
                of: [(key: String, language: SmartTextService.CodeLanguage?, signature: Int)].self
            ) { group in
                for start in stride(from: 0, to: inputs.count, by: chunkSize) {
                    let end = min(start + chunkSize, inputs.count)
                    let slice = Array(inputs[start..<end])
                    group.addTask {
                        var partial: [(key: String, language: SmartTextService.CodeLanguage?, signature: Int)] = []
                        partial.reserveCapacity(slice.count)
                        for input in slice {
                            if Task.isCancelled { break }

                            let sample: String
                            if (input.searchText as NSString).length > input.maxLength {
                                sample = String(input.searchText.prefix(input.maxLength))
                            } else {
                                sample = input.searchText
                            }

                            let detected = SmartTextService.shared.detectCodeLanguage(in: sample) ??
                                (input.itemType == .code ? .unknown : nil)
                            partial.append((key: input.key, language: detected, signature: input.signature))
                        }
                        return partial
                    }
                }

                var merged: [(key: String, language: SmartTextService.CodeLanguage?, signature: Int)] = []
                merged.reserveCapacity(inputs.count)
                for await partial in group {
                    merged.append(contentsOf: partial)
                }
                return merged
            }
        }.value

        guard !results.isEmpty else { return }

        let commitTime = Date().timeIntervalSince1970
        for result in results {
            languageCache.setObject(
                LanguageCacheEntry(language: result.language, timestamp: commitTime, signature: result.signature),
                forKey: result.key as NSString
            )
        }
    }

    private func sizeMatches(_ item: ClipboardItem, filter: SearchRuleSizeFilter) -> Bool {
        let length = item.contentLength
        let targetValue = filter.value

        switch filter.op {
        case .greaterThan:
            return length > targetValue
        case .lessThan:
            return length < targetValue
        case .equals:
            return length == targetValue
        }
    }
}
