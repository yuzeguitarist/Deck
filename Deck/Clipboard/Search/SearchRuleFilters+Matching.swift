// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

private struct LanguageCacheInput: Sendable {
    let key: String
    let signature: Int
    let itemType: ClipItemType
    let searchText: String
    let maxLength: Int
}

final class LanguageCacheEntry: NSObject {
    let language: SmartTextService.CodeLanguage?
    let timestamp: TimeInterval
    let signature: Int

    init(language: SmartTextService.CodeLanguage?, timestamp: TimeInterval, signature: Int) {
        self.language = language
        self.timestamp = timestamp
        self.signature = signature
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

        if let appFilter, !appFilter.matches(appName: item.appName, appPath: item.appPath) {
            return false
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

    var appFilter: AppFilter? {
        guard !appNames.isEmpty || !appNamesExclude.isEmpty else { return nil }
        return AppFilter(included: appNames, excluded: appNamesExclude)
    }

    nonisolated struct AppFilter: Sendable {
        let included: [String]
        let excluded: [String]

        func matches(appName: String, appPath: String) -> Bool {
            let bundleName = SearchQuery.appBundleName(from: appPath)
            let name = SearchRuleParser.normalizeAppName(appName).noSpaces
            let bundle = SearchRuleParser.normalizeAppName(bundleName).noSpaces

            func matchesRule(_ raw: String) -> Bool {
                let query = SearchRuleParser.normalizeAppQuery(raw).noSpaces
                guard !query.isEmpty else { return false }
                return SearchQueryMatcher.foldedContains(query, in: name)
                    || (!bundle.isEmpty && SearchQueryMatcher.foldedContains(query, in: bundle))
                    || SearchAppAliases.matches(query: raw, appName: appName, bundleName: bundleName)
            }

            return (included.isEmpty || included.contains(where: matchesRule))
                && !excluded.contains(where: matchesRule)
        }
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
