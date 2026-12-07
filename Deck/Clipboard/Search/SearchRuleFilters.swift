// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Search rule filters (rule selection triggered by "/").

import Foundation

enum SearchRuleCompareOp: String, Equatable {
    case greaterThan = ">"
    case lessThan = "<"
    case equals = "="
}

struct SearchRuleSizeFilter: Equatable {
    let op: SearchRuleCompareOp
    let value: Int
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
    static let languageCacheTTL: TimeInterval = 24 * 60 * 60
    static let languageCache: NSCache<NSString, LanguageCacheEntry> = {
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
