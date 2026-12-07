// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Dispatch
import Observation
@preconcurrency import SQLite

extension DeckDataStore {
    func buildRuleFilterExpression(_ ruleFilters: SearchRuleFilters) -> Expression<Bool>? {
        var expr: Expression<Bool>?

        if !ruleFilters.dateIntervals.isEmpty {
            var includeExpr: Expression<Bool>?
            for interval in ruleFilters.dateIntervals {
                let start = Int64(interval.start.timeIntervalSince1970)
                let end = Int64(interval.end.timeIntervalSince1970)
                let dateExpr = (Col.ts >= start) && (Col.ts < end)
                if let existing = includeExpr {
                    includeExpr = existing || dateExpr
                } else {
                    includeExpr = dateExpr
                }
            }
            if let includeExpr {
                expr = expr == nil ? includeExpr : (expr! && includeExpr)
            }
        }

        if !ruleFilters.dateIntervalsExclude.isEmpty {
            var excludeExpr: Expression<Bool>?
            for interval in ruleFilters.dateIntervalsExclude {
                let start = Int64(interval.start.timeIntervalSince1970)
                let end = Int64(interval.end.timeIntervalSince1970)
                let dateExpr = (Col.ts >= start) && (Col.ts < end)
                if let existing = excludeExpr {
                    excludeExpr = existing || dateExpr
                } else {
                    excludeExpr = dateExpr
                }
            }
            if let excludeExpr {
                expr = expr == nil ? !excludeExpr : (expr! && !excludeExpr)
            }
        }

        if !ruleFilters.appNames.isEmpty, !DeckUserDefaults.securityModeEnabled {
            let lowerApp = Expression<String>(literal: "LOWER(app_name)")
            let noSpaceApp = Expression<String>(literal: "REPLACE(LOWER(app_name), ' ', '')")
            var includeExpr: Expression<Bool>?
            for rawApp in ruleFilters.appNames {
                let normalized = rawApp.trimmingCharacters(in: .whitespacesAndNewlines)
                if normalized.isEmpty { continue }
                let q = normalized.lowercased()
                let qNoSpaces = q.replacingOccurrences(of: " ", with: "")
                let appExpr = lowerApp.like("%\(q)%") || noSpaceApp.like("%\(qNoSpaces)%")
                if let existing = includeExpr {
                    includeExpr = existing || appExpr
                } else {
                    includeExpr = appExpr
                }
            }
            if let includeExpr {
                expr = expr == nil ? includeExpr : (expr! && includeExpr)
            }
        }

        if !ruleFilters.appNamesExclude.isEmpty, !DeckUserDefaults.securityModeEnabled {
            let lowerApp = Expression<String>(literal: "LOWER(app_name)")
            let noSpaceApp = Expression<String>(literal: "REPLACE(LOWER(app_name), ' ', '')")
            var excludeExpr: Expression<Bool>?
            for rawApp in ruleFilters.appNamesExclude {
                let normalized = rawApp.trimmingCharacters(in: .whitespacesAndNewlines)
                if normalized.isEmpty { continue }
                let q = normalized.lowercased()
                let qNoSpaces = q.replacingOccurrences(of: " ", with: "")
                let appExpr = lowerApp.like("%\(q)%") || noSpaceApp.like("%\(qNoSpaces)%")
                if let existing = excludeExpr {
                    excludeExpr = existing || appExpr
                } else {
                    excludeExpr = appExpr
                }
            }
            if let excludeExpr {
                expr = expr == nil ? !excludeExpr : (expr! && !excludeExpr)
            }
        }

        func typeExpr(for type: SearchRuleContentType) -> Expression<Bool>? {
            switch type {
            case .image:
                return Col.itemType == "image"
            case .code:
                return Col.itemType == "code"
            case .url:
                return Col.itemType == "url"
            case .file:
                return Col.itemType == "file"
            case .text:
                return (Col.itemType == "text") || (Col.itemType == "richText")
            case .color:
                return Col.itemType == "color"
            case .lan:
                return Col.receivedFromLan == true
            }
        }

        if !ruleFilters.includeTypes.isEmpty {
            var includeExpr: Expression<Bool>?
            for t in ruleFilters.includeTypes {
                guard let tExpr = typeExpr(for: t) else { continue }
                if let existing = includeExpr {
                    includeExpr = existing || tExpr
                } else {
                    includeExpr = tExpr
                }
            }
            if let includeExpr {
                expr = expr == nil ? includeExpr : (expr! && includeExpr)
            }
        }

        if !ruleFilters.excludeTypes.isEmpty {
            var excludeExpr: Expression<Bool>?
            for t in ruleFilters.excludeTypes {
                guard let tExpr = typeExpr(for: t) else { continue }
                if let existing = excludeExpr {
                    excludeExpr = existing || tExpr
                } else {
                    excludeExpr = tExpr
                }
            }
            if let excludeExpr {
                expr = expr == nil ? !excludeExpr : (expr! && !excludeExpr)
            }
        }

        if !ruleFilters.includeLanguages.isEmpty {
            let langTypeExpr: Expression<Bool> = (Col.itemType == "text") ||
                (Col.itemType == "richText") ||
                (Col.itemType == "code")
            expr = expr == nil ? langTypeExpr : (expr! && langTypeExpr)
        }

        if !ruleFilters.sizeFilters.isEmpty || !ruleFilters.sizeFiltersExclude.isEmpty {
            let textLikeExpr: Expression<Bool> = (Col.itemType == "text") ||
                (Col.itemType == "richText") ||
                (Col.itemType == "code") ||
                (Col.itemType == "url") ||
                (Col.itemType == "color")

            func lengthExpr(for filter: SearchRuleSizeFilter) -> Expression<Bool> {
                switch filter.op {
                case .greaterThan:
                    return Col.length > filter.value
                case .lessThan:
                    return Col.length < filter.value
                case .equals:
                    return Col.length == filter.value
                }
            }

            if !ruleFilters.sizeFilters.isEmpty {
                var includeExpr: Expression<Bool>?
                for filter in ruleFilters.sizeFilters {
                    let filterExpr = lengthExpr(for: filter)
                    if let existing = includeExpr {
                        includeExpr = existing || filterExpr
                    } else {
                        includeExpr = filterExpr
                    }
                }
                if let includeExpr {
                    let sizeExpr = (textLikeExpr && includeExpr) || !textLikeExpr
                    expr = expr == nil ? sizeExpr : (expr! && sizeExpr)
                }
            }

            if !ruleFilters.sizeFiltersExclude.isEmpty {
                var excludeExpr: Expression<Bool>?
                for filter in ruleFilters.sizeFiltersExclude {
                    let filterExpr = lengthExpr(for: filter)
                    if let existing = excludeExpr {
                        excludeExpr = existing || filterExpr
                    } else {
                        excludeExpr = filterExpr
                    }
                }
                if let excludeExpr {
                    let sizeExpr = (textLikeExpr && !excludeExpr) || !textLikeExpr
                    expr = expr == nil ? sizeExpr : (expr! && sizeExpr)
                }
            }
        }

        return expr
    }

    nonisolated static func prioritizeTitleMatches<Item>(
        _ items: [Item],
        keyword: String,
        useRegex: Bool,
        title: (Item) -> String?
    ) -> [Item] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }

        let regex = useRegex ? RegexCache.shared.regex(for: trimmed) : nil
        let compareOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var matches: [Item] = []
        var rest: [Item] = []
        matches.reserveCapacity(min(items.count, 64))
        rest.reserveCapacity(items.count)

        for item in items {
            guard let title = title(item), !title.isEmpty else {
                rest.append(item)
                continue
            }

            let isMatch: Bool
            if let regex {
                let range = NSRange(title.startIndex..., in: title)
                isMatch = regex.firstMatch(in: title, options: [], range: range) != nil
            } else if let ascii = SearchService.asciiCaseInsensitiveContains(trimmed, in: title) {
                isMatch = ascii
            } else {
                isMatch = title.range(of: trimmed, options: compareOptions) != nil
            }

            if isMatch {
                matches.append(item)
            } else {
                rest.append(item)
            }
        }

        guard !matches.isEmpty else { return items }
        matches.append(contentsOf: rest)
        return matches
    }
}
