// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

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

    /// User search-bar & AI/CLI query parsing:
    /// 1) Parse UI marker tokens inserted via the `/` picker
    /// 2) Unless the remaining keyword is an explicit `/regex/`, also parse typed rules
    ///    such as `app:Safari`, `type:image`, `-app:Terminal`, `date:today`, or `/app:Safari`.
    static func parseUserQuery(_ query: String) -> ParsedSearchQuery {
        let markerParsed = parse(query)
        let typedParsed = parseTypedRules(markerParsed.keyword)
        return ParsedSearchQuery(
            keyword: typedParsed.keyword,
            ruleFilters: markerParsed.ruleFilters.merged(with: typedParsed.ruleFilters)
        )
    }

    /// Where a rule stands in a query, for the search field to mark it.
    struct RulePiece: Equatable {
        let kind: SearchRuleKind
        /// From the marker, if there is one, to the end of the value.
        let range: NSRange
        /// The prefix, such as `date:`.
        let prefix: NSRange
        /// Whether it was put in through the `/` picker, which writes a marker of no width before it.
        let hasMarker: Bool
    }

    /// The rules of `query`, found the way `parseUserQuery` finds them. What an input method has `composed` is
    /// one word, also where it shows spaces between the syllables.
    static func rulePieces(in query: String, composed: NSRange? = nil) -> [RulePiece] {
        let chars = Array(composed.map { joined($0, in: query) } ?? query)
        var offsets = [0]
        offsets.reserveCapacity(chars.count + 1)
        for char in chars { offsets.append(offsets[offsets.count - 1] + char.utf16.count) }
        func range(_ start: Int, _ end: Int) -> NSRange { NSRange(location: offsets[start], length: offsets[end] - offsets[start]) }

        var pieces: [RulePiece] = []
        var i = 0
        var inQuotes = false
        while i < chars.count {
            let hasMarker = chars[i] == SearchRuleToken.marker
            if chars[i] == "\"" { inQuotes = inQuotes ? false : chars[(i + 1)...].contains("\"") }
            let hasBoundary = !inQuotes && (i == 0 || chars[i - 1].isWhitespace)
            if !hasMarker, hasBoundary, chars[i] == "/", let regexEnd = explicitRegexEndIndex(startingAt: i, in: chars) {
                i = regexEnd
                continue
            }
            let prefixStart = hasMarker || chars[i] == "/" ? i + 1 : i
            guard hasMarker || hasBoundary, let match = matchPrefix(at: prefixStart, in: chars, requiresBoundary: false) else {
                i += 1
                continue
            }
            let prefixEnd = prefixStart + match.length
            var valueStart = prefixEnd
            while prefixStart > i, valueStart < chars.count, chars[valueStart].isWhitespace { valueStart += 1 }
            var (value, end) = parseRuleValue(from: chars, start: valueStart)
            if match.kind == .date || match.kind == .dateExclude {
                (value, end) = extendDateRuleValueIfNeeded(initial: value, from: chars, endIndex: end, stopAtSlashRule: !hasMarker)
            }
            guard hasMarker || !filters(for: match.kind, value: value).isEmpty else {
                i += 1
                continue
            }
            pieces.append(RulePiece(
                kind: match.kind, range: range(i, value.isEmpty ? prefixEnd : end), prefix: range(prefixStart, prefixEnd), hasMarker: hasMarker
            ))
            i = max(end, i + 1)
        }
        return pieces
    }

    private static func joined(_ composed: NSRange, in query: String) -> String {
        let text = query as NSString
        guard composed.length > 0, NSMaxRange(composed) <= text.length else { return query }
        let word = String(utf16CodeUnits: text.substring(with: composed).utf16.map { unit in
            Unicode.Scalar(unit).map(CharacterSet.whitespaces.contains) == true ? 0x5F : unit
        }, count: composed.length)
        return text.replacingCharacters(in: composed, with: word)
    }

    /// AI search input parsing (shares unified marker + typed rule parsing with the panel search bar).
    static func parseForAISearchText(_ query: String) -> ParsedSearchQuery {
        parseUserQuery(query)
    }

    /// Reused by AI structured-rule assembly: converts a single kind/value into filters.
    static func filters(for kind: SearchRuleKind, value: String) -> SearchRuleFilters {
        var filters = SearchRuleFilters()
        apply(kind: kind, value: value, filters: &filters)
        return filters
    }

    /// Without a slash the value has to follow at once and mean something: `app:Safari` is a rule,
    /// `type: urgent` and `type:text/html` are words.
    private static func parseTypedRules(_ query: String) -> ParsedSearchQuery {
        var filters = SearchRuleFilters()
        var keywordChars: [Character] = []

        let chars = Array(query)
        var i = 0
        var inQuotes = false
        while i < chars.count {
            if chars[i] == "\"" {
                if inQuotes {
                    inQuotes = false
                } else if chars[(i + 1)...].contains("\"") {
                    inQuotes = true
                }
                keywordChars.append(chars[i])
                i += 1
                continue
            }

            let hasBoundary = !inQuotes && (i == 0 || chars[i - 1].isWhitespace)
            if hasBoundary, chars[i] == "/", let regexEnd = explicitRegexEndIndex(startingAt: i, in: chars) {
                keywordChars.append(contentsOf: chars[i..<regexEnd])
                i = regexEnd
                continue
            }
            let prefixStart = chars[i] == "/" ? i + 1 : i
            if hasBoundary, let match = matchPrefix(at: prefixStart, in: chars, requiresBoundary: false) {
                let kind = match.kind
                var j = prefixStart + match.length

                while prefixStart > i, j < chars.count, chars[j].isWhitespace {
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

                let parsedFilters = self.filters(for: kind, value: value)
                if !parsedFilters.isEmpty {
                    filters.merge(with: parsedFilters)
                    i = endIndex
                    if keywordChars.last?.isWhitespace == true {
                        while i < chars.count, chars[i].isWhitespace { i += 1 }
                    }
                    continue
                }
            }

            keywordChars.append(chars[i])
            i += 1
        }

        let keyword = String(keywordChars).trimmingCharacters(in: .whitespacesAndNewlines)
        return ParsedSearchQuery(keyword: keyword, ruleFilters: filters)
    }

    /// Detects an explicit `/regex/` span starting at `start` so typed rules can coexist with
    /// regexes whose pattern starts with a rule-like prefix (e.g. `type:text /app:.*bar/`).
    private static func explicitRegexEndIndex(startingAt start: Int, in chars: [Character]) -> Int? {
        guard start < chars.count, chars[start] == "/" else { return nil }

        // A whole regex may contain unescaped path separators. A leading slash rule,
        // however, can be followed by a separate regex (e.g. `/app:Finder /foo/`).
        if chars.count - start > 2, chars.last == "/",
           let prefix = matchPrefix(at: start + 1, in: chars, requiresBoundary: false) {
            var value = start + 1 + prefix.length
            while value < chars.count, chars[value].isWhitespace { value += 1 }
            if value < chars.count, chars[value] == "/" { return chars.count }
        } else if chars.count - start > 2, chars.last == "/" {
            return chars.count
        }

        // Stop at the next slash-prefixed token so unsuccessful probes never rescan the suffix.
        var index = start + 1
        while index < chars.count {
            if chars[index] == "\\" {
                index += 2
                continue
            }
            if chars[index] == "/" {
                if index > start + 1, index + 1 == chars.count || chars[index + 1].isWhitespace {
                    return index + 1
                }
                if chars[index - 1].isWhitespace { return nil }
            }
            index += 1
        }

        return nil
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
            var extra = SearchRuleFilters()
            extra.appNames = parseAppNames(trimmed)
            filters.merge(with: extra)
        case .appExclude:
            var extra = SearchRuleFilters()
            extra.appNamesExclude = parseAppNames(trimmed)
            filters.merge(with: extra)
        case .date:
            var extra = SearchRuleFilters()
            extra.dateIntervals = parseDateIntervals(trimmed)
            filters.merge(with: extra)
        case .dateExclude:
            var extra = SearchRuleFilters()
            extra.dateIntervalsExclude = parseDateIntervals(trimmed)
            filters.merge(with: extra)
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
            if !inQuotes, c.isWhitespace || c == SearchRuleToken.marker { break }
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

        // A valid first date in a '+' list must not absorb keywords after the last date.
        for count in stride(from: tokens.count, through: 2, by: -1) {
            let candidate = tokens.prefix(count).joined(separator: " ")
            let parts = candidate.split(separator: "+", omittingEmptySubsequences: false)
            if parts.allSatisfy({ parseDateInterval(String($0)) != nil }) {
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
            let lower = trimmed.lowercased()
            if let direct = SearchRuleContentType(rawValue: lower) {
                return direct
            }
            if let alias = SearchQuery.contentTypeRuleName(for: lower) {
                return SearchRuleContentType(rawValue: alias)
            }
            return nil
        }
    }

    private static func parseLanguages(_ value: String) -> [SmartTextService.CodeLanguage] {
        let normalized = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "c++", with: "cpp", options: .caseInsensitive)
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
    nonisolated static func normalizeAppQuery(_ raw: String) -> (withSpaces: String, noSpaces: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let withSpaces = trimmed.lowercased()
        let noSpaces = withSpaces.replacingOccurrences(of: " ", with: "")
        return (withSpaces, noSpaces)
    }

    nonisolated static func normalizeAppName(_ raw: String) -> (withSpaces: String, noSpaces: String) {
        let withSpaces = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let noSpaces = withSpaces.replacingOccurrences(of: " ", with: "")
        return (withSpaces, noSpaces)
    }
}
