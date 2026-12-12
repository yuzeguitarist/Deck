// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
@preconcurrency import SQLite

extension DeckDataStore {
    func currentSearchQueryTags() -> [SearchQueryTag] {
        DeckTag.assignableTags.map { tag in
            SearchQueryTag(id: tag.id, name: tag.name, isImportant: tag.isImportant)
        }
    }

    private func appRuleFilterClause(_ ruleFilters: SearchRuleFilters) -> DeckSQLManager.SQLFilterClause? {
        guard !ruleFilters.appNames.isEmpty || !ruleFilters.appNamesExclude.isEmpty,
              !DeckUserDefaults.securityModeEnabled else { return nil }

        var predicates: [String] = []
        var bindings: [DeckSQLManager.SQLFilterBinding] = []
        func appendAppCondition(for names: [String], exclude: Bool) {
            var parts: [String] = []
            for rawApp in names {
                let query = SearchRuleParser.normalizeAppQuery(rawApp)
                guard !query.noSpaces.isEmpty else { continue }
                // Omitted spaces work in both directions. Keep aliases exact so "vscode" cannot match Xcode.
                let name = "REPLACE(app_name, ' ', '')"
                let bundle = "REPLACE(app_bundle(app_path), ' ', '')"
                var appTerms = [
                    "folded_contains(?, \(name)) = 1",
                    "(app_path != '' AND folded_contains(?, \(bundle)) = 1)"
                ]
                bindings.append(.string(query.noSpaces))
                bindings.append(.string(query.noSpaces))

                let aliases = SearchAppAliases.expandedMatchNames(forQuery: rawApp).map(SearchQuery.removingSpaces)
                if !aliases.isEmpty {
                    let placeholders = Array(repeating: "?", count: aliases.count).joined(separator: ",")
                    appTerms.append("LOWER(\(name)) IN (\(placeholders))")
                    for alias in aliases { bindings.append(.string(alias)) }
                    appTerms.append("(app_path != '' AND LOWER(\(bundle)) IN (\(placeholders)))")
                    for alias in aliases { bindings.append(.string(alias)) }
                }
                parts.append("(\(appTerms.joined(separator: " OR ")))")
            }
            guard !parts.isEmpty else { return }
            let joined = parts.joined(separator: " OR ")
            predicates.append(exclude ? "NOT (\(joined))" : "(\(joined))")
        }

        appendAppCondition(for: ruleFilters.appNames, exclude: false)
        appendAppCondition(for: ruleFilters.appNamesExclude, exclude: true)
        guard !predicates.isEmpty else { return nil }
        return DeckSQLManager.SQLFilterClause(predicates: predicates, bindings: bindings)
    }

    func buildRuleFilterSQLClause(_ ruleFilters: SearchRuleFilters) -> DeckSQLManager.SQLFilterClause? {
        guard !ruleFilters.isEmpty else { return nil }
        var predicates: [String] = []
        var bindings: [DeckSQLManager.SQLFilterBinding] = []

        if !ruleFilters.dateIntervals.isEmpty {
            var parts: [String] = []
            for interval in ruleFilters.dateIntervals {
                parts.append("(timestamp >= ? AND timestamp < ?)")
                bindings.append(.int64(Int64(interval.start.timeIntervalSince1970)))
                bindings.append(.int64(Int64(interval.end.timeIntervalSince1970)))
            }
            predicates.append("(\(parts.joined(separator: " OR ")))")
        }

        if !ruleFilters.dateIntervalsExclude.isEmpty {
            var parts: [String] = []
            for interval in ruleFilters.dateIntervalsExclude {
                parts.append("(timestamp >= ? AND timestamp < ?)")
                bindings.append(.int64(Int64(interval.start.timeIntervalSince1970)))
                bindings.append(.int64(Int64(interval.end.timeIntervalSince1970)))
            }
            predicates.append("NOT (\(parts.joined(separator: " OR ")))")
        }

        if let appClause = appRuleFilterClause(ruleFilters) {
            predicates.append(contentsOf: appClause.predicates)
            bindings.append(contentsOf: appClause.bindings)
        }

        func typePredicate(for type: SearchRuleContentType) -> String {
            switch type {
            case .image: return "item_type = 'image'"
            case .code: return "item_type = 'code'"
            case .url: return "item_type = 'url'"
            case .file: return "item_type = 'file'"
            case .text: return "(item_type = 'text' OR item_type = 'richText')"
            case .color: return "item_type = 'color'"
            case .lan: return "received_from_lan = 1"
            }
        }

        if !ruleFilters.includeTypes.isEmpty {
            let parts = ruleFilters.includeTypes.map(typePredicate(for:))
            predicates.append("(\(parts.joined(separator: " OR ")))")
        }

        if !ruleFilters.excludeTypes.isEmpty {
            let parts = ruleFilters.excludeTypes.map(typePredicate(for:))
            predicates.append("NOT (\(parts.joined(separator: " OR ")))")
        }

        if !ruleFilters.includeLanguages.isEmpty {
            predicates.append("item_type IN ('text', 'richText', 'code')")
        }

        if !ruleFilters.sizeFilters.isEmpty || !ruleFilters.sizeFiltersExclude.isEmpty {
            let textLikeSQL = "item_type IN ('text', 'richText', 'code', 'url', 'color')"
            func sizePredicate(for filter: SearchRuleSizeFilter) -> String {
                bindings.append(.int(filter.value))
                switch filter.op {
                case .greaterThan: return "content_length > ?"
                case .lessThan: return "content_length < ?"
                case .equals: return "content_length = ?"
                }
            }

            if !ruleFilters.sizeFilters.isEmpty {
                let parts = ruleFilters.sizeFilters.map(sizePredicate(for:))
                predicates.append("((\(textLikeSQL) AND (\(parts.joined(separator: " OR ")))) OR NOT (\(textLikeSQL)))")
            }

            if !ruleFilters.sizeFiltersExclude.isEmpty {
                let parts = ruleFilters.sizeFiltersExclude.map(sizePredicate(for:))
                predicates.append("((\(textLikeSQL) AND NOT (\(parts.joined(separator: " OR ")))) OR NOT (\(textLikeSQL)))")
            }
        }

        guard !predicates.isEmpty else { return nil }
        return DeckSQLManager.SQLFilterClause(predicates: predicates, bindings: bindings)
    }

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

        if let appClause = appRuleFilterClause(ruleFilters) {
            let appExpr = Expression<Bool>(appClause.predicates.joined(separator: " AND "), appClause.sqliteBindings)
            expr = expr.map { $0 && appExpr } ?? appExpr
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
