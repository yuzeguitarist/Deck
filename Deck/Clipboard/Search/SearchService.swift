// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Hybrid Search Service
// Supports Exact / Fuzzy / Regex / Mixed search modes

import Foundation

#if canImport(AppKit)
import AppKit
#endif

// MARK: - Search Result

nonisolated struct SearchMatch {
    let item: ClipboardItem
    var score: Double?
    var matchRanges: [Range<String.Index>]

    init(item: ClipboardItem, score: Double? = nil, matchRanges: [Range<String.Index>] = []) {
        self.item = item
        self.score = score
        self.matchRanges = matchRanges
    }
}

struct SearchSnapshot: Sendable {
    let uniqueId: String
    let rowId: Int64
    let timestamp: Int64
    let title: String
    let text: String
    let appName: String
    let appPath: String
    let itemType: String
    let pasteboardType: String
    let tagId: Int
    let receivedFromLAN: Bool

    nonisolated init(
        uniqueId: String,
        rowId: Int64,
        timestamp: Int64,
        title: String,
        text: String,
        appName: String,
        appPath: String = "",
        itemType: String = "",
        pasteboardType: String = "",
        tagId: Int = -1,
        receivedFromLAN: Bool = false
    ) {
        self.uniqueId = uniqueId
        self.rowId = rowId
        self.timestamp = timestamp
        self.title = title
        self.text = text
        self.appName = appName
        self.appPath = appPath
        self.itemType = itemType
        self.pasteboardType = pasteboardType
        self.tagId = tagId
        self.receivedFromLAN = receivedFromLAN
    }

    nonisolated var candidate: SearchCandidate {
        SearchCandidate(
            title: title,
            text: text,
            appName: appName,
            appPath: appPath,
            itemType: itemType,
            pasteboardType: pasteboardType,
            tagId: tagId,
            receivedFromLAN: receivedFromLAN,
            timestamp: timestamp
        )
    }
}

// MARK: - Search Service

nonisolated final class SearchService: @unchecked Sendable {
    nonisolated static let shared = SearchService()

    nonisolated private let fuse = FuseSearch(threshold: 0.6)

    private nonisolated final class PreparedTextBox: NSObject, @unchecked Sendable {
        let text: String
        init(_ text: String) {
            self.text = text
        }
    }

    /// Cache prepared lowercased texts across keystrokes to avoid repeated work while typing.
    /// Stores native Swift `String` values inside `PreparedTextBox` so `utf8.withContiguousStorageIfAvailable`
    /// always hits without bridging back from UTF-16 `NSString`.
    nonisolated(unsafe) private let preparedLowercasedTextCache = SearchService.makePreparedTextCache()

    private nonisolated static func makePreparedTextCache() -> NSCache<NSString, PreparedTextBox> {
        let cache = NSCache<NSString, PreparedTextBox>()
        cache.countLimit = 800
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }

    private var sensitiveCacheObservers: [NSObjectProtocol] = []

    private init() {
#if canImport(AppKit)
        // In security mode, clear plaintext cache when the app/session becomes inactive.
        sensitiveCacheObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.willResignActiveNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.invalidateSensitiveCachesIfNeeded()
                }
            }
        )
        sensitiveCacheObservers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.sessionDidResignActiveNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.invalidateSensitiveCachesIfNeeded()
                }
            }
        )
#endif
    }

    @MainActor
    private func invalidateSensitiveCachesIfNeeded() {
        guard DeckUserDefaults.securityModeEnabled else { return }
        preparedLowercasedTextCache.removeAllObjects()
    }

    func clearPreparedTextCache() {
        preparedLowercasedTextCache.removeAllObjects()
    }

    func invalidatePreparedTextCache(for uniqueId: String) {
        preparedLowercasedTextCache.removeObject(forKey: Self.preparedTextCacheKey(uniqueId, namespace: "item"))
        preparedLowercasedTextCache.removeObject(forKey: Self.preparedTextCacheKey(uniqueId, namespace: "snapshot"))
    }

    nonisolated private static func preparedTextCacheKey(_ uniqueId: String, namespace: String) -> NSString {
        "\(namespace)\u{1e}\(uniqueId)" as NSString
    }

    /// Search items using the specified mode
    /// - Returns: Array of search matches sorted by relevance
    @MainActor
    func search(query: String, within items: [ClipboardItem], mode: SearchMode) -> [SearchMatch] {
        // Frequently called while user is typing; bail out early when cancelled.
        guard !Task.isCancelled else { return [] }
        guard !query.isEmpty else {
            return items.map { SearchMatch(item: $0) }
        }

        switch mode {
        case .exact:
            return exactSearch(query: query, within: items)
        case .fuzzy:
            return fuzzySearch(query: query, within: items)
        case .regex:
            return regexSearch(query: query, within: items)
        case .mixed:
            return mixedSearch(query: query, within: items)
        case .semantic:
            return mixedSearch(query: query, within: items)
        }
    }

    /// Search snapshots off the main actor and return ordered uniqueIds.
    nonisolated func searchUniqueIds(
        query: String,
        within snapshots: [SearchSnapshot],
        mode: SearchMode,
        tags: [SearchQueryTag] = [],
        cachePreparedText: Bool = true
    ) -> [String] {
        searchUniqueIds(
            query: SearchQuery(query, tags: tags), within: snapshots, mode: mode, cachePreparedText: cachePreparedText
        )
    }

    nonisolated func searchUniqueIds(
        query searchQuery: SearchQuery,
        within snapshots: [SearchSnapshot],
        mode: SearchMode,
        cachePreparedText: Bool = true
    ) -> [String] {
        guard !Task.isCancelled else { return [] }
        let query = searchQuery.raw
        guard !query.isEmpty else { return snapshots.map { $0.uniqueId } }

        switch mode {
        case .exact:
            return exactSearchIds(query: query, searchQuery: searchQuery, within: snapshots)
        case .fuzzy:
            return fuzzySearchIds(
                query: query,
                searchQuery: searchQuery,
                within: snapshots,
                cachePreparedText: cachePreparedText
            )
        case .regex:
            return regexSearchIds(query: query, within: snapshots)
        case .mixed, .semantic:
            return mixedSearchIds(
                query: query,
                searchQuery: searchQuery,
                within: snapshots,
                cachePreparedText: cachePreparedText
            )
        }
    }

    // MARK: - Exact Search

    @MainActor
    private func exactSearch(query: String, within items: [ClipboardItem]) -> [SearchMatch] {
        var results: [SearchMatch] = []
        results.reserveCapacity(min(items.count, 64))

        for item in items {
            if Task.isCancelled { return [] }
            let searchText = item.searchableText
            if let range = searchText.range(of: query, options: .caseInsensitive) {
                results.append(SearchMatch(item: item, score: 0, matchRanges: [range]))
            }
        }

        return results.sorted { lhs, rhs in
            Self.isMoreRecent(lhs.item, than: rhs.item)
        }
    }

    nonisolated private func exactSearchIds(
        query: String,
        searchQuery: SearchQuery,
        within snapshots: [SearchSnapshot]
    ) -> [String] {
        if searchQuery.usesFacetedSearch {
            let prepared = SearchQueryMatcher.PreparedQuery(searchQuery)
            var scored: [(snapshot: SearchSnapshot, score: SearchMatchScore)] = []
            scored.reserveCapacity(min(snapshots.count, 64))

            for snapshot in snapshots {
                if Task.isCancelled { return [] }
                if let match = SearchQueryMatcher.evaluateLiteral(prepared, against: snapshot.candidate) {
                    scored.append((snapshot, match))
                }
            }

            if Task.isCancelled { return [] }
            scored.sort { lhs, rhs in
                if lhs.score.tier != rhs.score.tier {
                    return lhs.score.tier > rhs.score.tier
                }
                // Preserve pure recency order within contiguous exact-phrase / direct single-term hits.
                if lhs.score.tier < 3 && lhs.score.totalScore != rhs.score.totalScore {
                    return lhs.score.totalScore > rhs.score.totalScore
                }
                return Self.isMoreRecent(lhs.snapshot, than: rhs.snapshot)
            }
            return scored.map { $0.snapshot.uniqueId }
        }

        var results: [SearchSnapshot] = []
        results.reserveCapacity(min(snapshots.count, 64))

        let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let preparedQuery = Self.prepareExactASCIINeedle(query)
        let allowCompactApp = query.count >= 3 && !query.contains(where: \.isWhitespace)
        for snapshot in snapshots {
            if Task.isCancelled { return [] }
            let bundleName = snapshot.appPath.isEmpty ? "" : SearchQuery.appBundleName(from: snapshot.appPath)
            let matches: Bool
            if let preparedQuery {
                matches = Self.containsExactPrepared(preparedQuery, in: snapshot.title, query: query, options: options)
                    || Self.containsExactPrepared(preparedQuery, in: snapshot.appName, query: query, options: options)
                    || (!bundleName.isEmpty && Self.containsExactPrepared(preparedQuery, in: bundleName, query: query, options: options))
                    || Self.containsExactPrepared(preparedQuery, in: snapshot.text, query: query, options: options)
                    || (allowCompactApp && (
                        (snapshot.appName.contains(where: \.isWhitespace)
                            && Self.containsExactPrepared(preparedQuery, in: SearchQuery.removingSpaces(snapshot.appName), query: query, options: options))
                        || (!bundleName.isEmpty && bundleName.contains(where: \.isWhitespace)
                            && Self.containsExactPrepared(preparedQuery, in: SearchQuery.removingSpaces(bundleName), query: query, options: options))
                    ))
            } else {
                matches = Self.containsExactQuery(query, in: snapshot.title, options: options)
                    || Self.containsExactQuery(query, in: snapshot.appName, options: options)
                    || (!bundleName.isEmpty && Self.containsExactQuery(query, in: bundleName, options: options))
                    || Self.containsExactQuery(query, in: snapshot.text, options: options)
                    || (allowCompactApp && (
                        (snapshot.appName.contains(where: \.isWhitespace)
                            && Self.containsExactQuery(query, in: SearchQuery.removingSpaces(snapshot.appName), options: options))
                        || (!bundleName.isEmpty && bundleName.contains(where: \.isWhitespace)
                            && Self.containsExactQuery(query, in: SearchQuery.removingSpaces(bundleName), options: options))
                    ))
            }
            if matches {
                results.append(snapshot)
            }
        }

        results.sort { lhs, rhs in
            Self.isMoreRecent(lhs, than: rhs)
        }
        return results.map { $0.uniqueId }
    }

    nonisolated var fuzzyThreshold: Double { fuse.threshold }

    nonisolated func prepareFuzzyPattern(_ query: String) -> FuseSearch.Pattern {
        FuseSearch.Pattern(lowercased: fuse.prepareLowercasedText(query))
    }

    nonisolated func scoreFuzzyLowercased(_ pattern: FuseSearch.Pattern, in rawText: String) -> Double? {
        rawText.isEmpty ? nil : fuse.scoreLowercased(pattern, in: fuse.prepareLowercasedText(rawText))
    }

    // MARK: - Fuzzy Search

    @MainActor
    private func fuzzySearch(query: String, within items: [ClipboardItem]) -> [SearchMatch] {
        var results: [SearchMatch] = []
        results.reserveCapacity(min(items.count, 64))
        let pattern = FuseSearch.Pattern(lowercased: query.lowercased())

        for item in items {
            if Task.isCancelled { return [] }
            let searchText = item.searchableText
            let nsKey = Self.preparedTextCacheKey(item.uniqueId, namespace: "item")
            let lowercased: String
            if let cached = preparedLowercasedTextCache.object(forKey: nsKey) {
                lowercased = cached.text
            } else {
                let prepared = fuse.prepareLowercasedText(searchText)
                preparedLowercasedTextCache.setObject(
                    PreparedTextBox(prepared),
                    forKey: nsKey,
                    cost: prepared.utf8.count
                )
                lowercased = prepared
            }

            guard let result = fuse.searchLowercased(
                pattern,
                in: lowercased
            ) else {
                continue
            }

            // Convert Int ranges to String.Index ranges without forcing `count` on long strings.
            let stringRanges: [Range<String.Index>] = result.ranges.compactMap { intRange in
                guard let startIndex = searchText.index(
                    searchText.startIndex,
                    offsetBy: intRange.lowerBound,
                    limitedBy: searchText.endIndex
                ),
                let endIndex = searchText.index(
                    searchText.startIndex,
                    offsetBy: intRange.upperBound,
                    limitedBy: searchText.endIndex
                ) else {
                    return nil
                }
                return startIndex..<endIndex
            }

            results.append(SearchMatch(item: item, score: result.score, matchRanges: stringRanges))
        }

        if Task.isCancelled { return [] }

        // Sort by score (lower is better), then recency for equal-scored hits.
        return results.sorted { lhs, rhs in
            Self.isBetterScore(lhs.score, than: rhs.score) ?? Self.isMoreRecent(lhs.item, than: rhs.item)
        }
    }

    @inline(__always)
    nonisolated private func scoreFieldRawOrCached(
        _ pattern: FuseSearch.Pattern, rawText: String, bestScore: Double?,
        cacheKey: String?, cachePreparedText: Bool
    ) -> Double? {
        guard !rawText.isEmpty else { return nil }
        switch fuse.scoreRawASCII(pattern, in: rawText, thresholdOverride: bestScore) {
        case .match(let score): return score
        case .noMatch: return nil
        case .needsUnicodeFallback: break
        }
        let lowerText: String
        if let cacheKey {
            let nsKey = Self.preparedTextCacheKey(cacheKey, namespace: "snapshot")
            if let cached = preparedLowercasedTextCache.object(forKey: nsKey) {
                lowerText = cached.text
            } else {
                let prepared = fuse.prepareLowercasedText(rawText)
                if cachePreparedText {
                    preparedLowercasedTextCache.setObject(PreparedTextBox(prepared), forKey: nsKey, cost: prepared.utf8.count)
                }
                lowerText = prepared
            }
        } else {
            lowerText = fuse.prepareLowercasedText(rawText)
        }
        return fuse.scoreLowercased(pattern, in: lowerText)
    }

    nonisolated private func fuzzySearchIds(
        query: String,
        searchQuery: SearchQuery,
        within snapshots: [SearchSnapshot],
        cachePreparedText: Bool,
        allowMultipleFuzzyTerms: Bool = true
    ) -> [String] {
        if searchQuery.usesFacetedSearch {
            let prepared = SearchQueryMatcher.PreparedQuery(searchQuery)
            let temporaryCache = cachePreparedText ? nil : Self.makePreparedTextCache()
            let writeCache = temporaryCache ?? preparedLowercasedTextCache
            var scored: [(snapshot: SearchSnapshot, score: SearchMatchScore)] = []
            scored.reserveCapacity(min(snapshots.count, 64))

            for snapshot in snapshots {
                if Task.isCancelled { return [] }
                let nsKey = Self.preparedTextCacheKey(snapshot.uniqueId, namespace: "snapshot")
                let cachedLower = (temporaryCache?.object(forKey: nsKey) ?? preparedLowercasedTextCache.object(forKey: nsKey))?.text
                if let match = SearchQueryMatcher.evaluateFuzzy(
                    prepared,
                    against: snapshot.candidate,
                    fuse: fuse,
                    lowercasedText: cachedLower,
                    allowMultipleFuzzyTerms: allowMultipleFuzzyTerms
                ) {
                    if cachedLower == nil && !snapshot.text.isEmpty {
                        let lowered = fuse.prepareLowercasedText(snapshot.text)
                        writeCache.setObject(PreparedTextBox(lowered), forKey: nsKey, cost: lowered.utf8.count)
                    }
                    scored.append((snapshot, match))
                }
            }

            if Task.isCancelled { return [] }
            scored.sort { lhs, rhs in
                if lhs.score != rhs.score {
                    return lhs.score > rhs.score
                }
                return Self.isMoreRecent(lhs.snapshot, than: rhs.snapshot)
            }
            return scored.map { $0.snapshot.uniqueId }
        }

        var results: [(snapshot: SearchSnapshot, score: Double)] = []
        results.reserveCapacity(min(snapshots.count, 64))
        let pattern = FuseSearch.Pattern(lowercased: fuse.prepareLowercasedText(query))

        for snapshot in snapshots {
            if Task.isCancelled { return [] }
            var bestScore = scoreFieldRawOrCached(
                pattern, rawText: snapshot.title, bestScore: nil, cacheKey: nil, cachePreparedText: false
            )
            // Score 0 is an exact substring. No other field can sort ahead of it.
            if bestScore != 0,
               let score = scoreFieldRawOrCached(
                pattern, rawText: snapshot.appName, bestScore: bestScore, cacheKey: nil, cachePreparedText: false
               ) {
                bestScore = min(bestScore ?? score, score)
            }
            let bundleName = snapshot.appPath.isEmpty ? "" : SearchQuery.appBundleName(from: snapshot.appPath)
            if bestScore != 0, !bundleName.isEmpty, bundleName != snapshot.appName,
               let r = fuse.searchLowercased(
                pattern,
                in: bundleName.lowercased(),
                includeRanges: false
               ) {
                bestScore = min(bestScore ?? r.score, r.score)
            }
            if bestScore != 0,
               let score = scoreFieldRawOrCached(
                pattern, rawText: snapshot.text, bestScore: bestScore,
                cacheKey: snapshot.uniqueId, cachePreparedText: cachePreparedText
               ) {
                bestScore = min(bestScore ?? score, score)
            }
            guard let score = bestScore else { continue }
            results.append((snapshot, score))
        }

        if Task.isCancelled { return [] }

        results.sort { lhs, rhs in
            Self.isBetterScore(lhs.score, than: rhs.score) ?? Self.isMoreRecent(lhs.snapshot, than: rhs.snapshot)
        }
        return results.map { $0.snapshot.uniqueId }
    }

    nonisolated private static func isBetterScore(_ lhs: Double?, than rhs: Double?) -> Bool? {
        let lhsScore = lhs.map { $0.isNaN ? 1.0 : $0 } ?? 1.0
        let rhsScore = rhs.map { $0.isNaN ? 1.0 : $0 } ?? 1.0
        if lhsScore < rhsScore { return true }
        if lhsScore > rhsScore { return false }
        return nil
    }

    @MainActor
    private static func isMoreRecent(_ lhs: ClipboardItem, than rhs: ClipboardItem) -> Bool {
        if lhs.timestamp != rhs.timestamp {
            return lhs.timestamp > rhs.timestamp
        }
        return (lhs.id ?? Int64.min) > (rhs.id ?? Int64.min)
    }

    nonisolated private static func isMoreRecent(_ lhs: SearchSnapshot, than rhs: SearchSnapshot) -> Bool {
        if lhs.timestamp != rhs.timestamp {
            return lhs.timestamp > rhs.timestamp
        }
        return lhs.rowId > rhs.rowId
    }

    // MARK: - Regex Search

    @MainActor
    private func regexSearch(query: String, within items: [ClipboardItem]) -> [SearchMatch] {
        // Validate regex
        guard let regex = RegexCache.shared.regex(for: query) else {
            return []
        }

        var results: [SearchMatch] = []
        results.reserveCapacity(min(items.count, 64))

        for item in items {
            if Task.isCancelled { return [] }
            let searchText = item.searchableText
            let nsRange = NSRange(searchText.startIndex..., in: searchText)

            if let match = regex.firstMatch(in: searchText, options: [], range: nsRange),
               let range = Range(match.range, in: searchText) {
                results.append(SearchMatch(item: item, score: 0, matchRanges: [range]))
            }
        }

        return results
    }

    nonisolated private func regexSearchIds(query: String, within snapshots: [SearchSnapshot]) -> [String] {
        guard let regex = RegexCache.shared.regex(for: query) else {
            return []
        }

        var results: [String] = []
        results.reserveCapacity(min(snapshots.count, 64))

        for snapshot in snapshots {
            if Task.isCancelled { return [] }
            if regex.firstMatch(
                in: snapshot.title,
                options: [],
                range: NSRange(snapshot.title.startIndex..., in: snapshot.title)
            ) != nil
                || regex.firstMatch(
                    in: snapshot.appName,
                    options: [],
                    range: NSRange(snapshot.appName.startIndex..., in: snapshot.appName)
                ) != nil
                || regex.firstMatch(
                    in: snapshot.text,
                    options: [],
                    range: NSRange(snapshot.text.startIndex..., in: snapshot.text)
                ) != nil {
                results.append(snapshot.uniqueId)
            }
        }

        return results
    }

    // MARK: - Mixed Search

    /// Mixed search: tries exact → regex → fuzzy in order
    @MainActor
    private func mixedSearch(query: String, within items: [ClipboardItem]) -> [SearchMatch] {
        // 1. Try exact match first
        var results = exactSearch(query: query, within: items)
        if Task.isCancelled { return [] }
        if !results.isEmpty {
            return results
        }

        // 2. Try regex if query looks like a regex pattern
        if shouldTryImplicitRegex(SearchQuery(query)) {
            results = regexSearch(query: query, within: items)
            if Task.isCancelled { return [] }
            if !results.isEmpty {
                return results
            }
        }

        // 3. Fall back to fuzzy search
        results = fuzzySearch(query: query, within: items)
        return results
    }

    nonisolated private func mixedSearchIds(
        query: String,
        searchQuery: SearchQuery,
        within snapshots: [SearchSnapshot],
        cachePreparedText: Bool
    ) -> [String] {
        var results = exactSearchIds(query: query, searchQuery: searchQuery, within: snapshots)
        if Task.isCancelled { return [] }
        if !results.isEmpty {
            return results
        }

        // A filename extension such as ".png" contains a literal dot.
        if shouldTryImplicitRegex(searchQuery) {
            results = regexSearchIds(query: query, within: snapshots)
            if Task.isCancelled { return [] }
            if !results.isEmpty {
                return results
            }
        }

        results = fuzzySearchIds(
            query: query,
            searchQuery: searchQuery,
            within: snapshots,
            cachePreparedText: cachePreparedText,
            allowMultipleFuzzyTerms: false
        )
        return results
    }

    /// Check if query looks like a regex pattern
    nonisolated private func shouldTryImplicitRegex(_ parsed: SearchQuery) -> Bool {
        guard !parsed.terms.contains(where: { $0.isQuoted }) else { return false }
        let query = parsed.raw
        // A date or type word can be literal text inside a pattern. A lone dot in
        // a filename or extension must not turn a facet into a regex wildcard.
        if parsed.terms.contains(where: { $0.hasFacetHints }),
           !query.contains(where: { "^$[](){}|\\+?".contains($0) }), !query.contains(".*") { return false }
        // Let filename matching handle stem wildcards. Explicit /regex/ still works.
        if query.contains("*."), let ext = query.split(separator: ".").last,
           ext.allSatisfy({ $0.isLetter || $0.isNumber }) { return false }
        return Self.looksLikeRegexQuery(query)
    }

    nonisolated static func looksLikeRegexQuery(_ query: String) -> Bool {
        // Check for common regex metacharacters
        let regexIndicators: [Character] = ["*", "+", "?", "^", "$", "[", "]", "(", ")", "{", "}", "|", "\\", "."]
        return query.contains(where: { regexIndicators.contains($0) })
    }
}
