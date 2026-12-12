// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import SQLite

extension DeckDataStore {
    struct SemanticFacetPlan: Sendable {
        /// Unquoted query terms recognized as non-conflicting facets or exact/alias app matches.
        let inferredFacetTerms: [SearchQueryTerm]
        /// SQL filter for the conjunction of all active inferred facets/apps.
        let inferredSQLFilter: DeckSQLManager.SQLFilterClause?
        /// Explicit `ruleFilterClause` combined with `inferredSQLFilter` for `vec0` pre-filtering.
        let combinedVecFilter: DeckSQLManager.SQLFilterClause?
        /// Plaintext-column SQLite.swift expression for Security Mode pre-filtering.
        let inferredSecurityFilterExpr: Expression<Bool>?
        /// Meaningful `>= 2`-char content terms left after stripping recognized facet/app terms.
        /// Empty when no facet terms were stripped (use full query) or when only facets/1-char
        /// tokens remained (pure facet/metadata/short-filename query).
        let semanticResidualQuery: String
        /// True only when a single-word content-bearing type/app noun (e.g. `"photos"`, `"music"`,
        /// `"weather"`) has 0 literal/facet hits and may fall back to pure semantic search.
        let allowsSingleTermZeroHitSemanticFallback: Bool

        /// True when the query consists purely of recognized facets/apps plus at most 1-char
        /// filename/letter tokens (e.g. `"image finder a png"`, `"图片 访达 png"`, `"image today"`).
        var isPureFacetOrShortQuery: Bool {
            !inferredFacetTerms.isEmpty && semanticResidualQuery.count < 2
        }

        /// True when the query combines recognized facets/apps with `>= 2`-char semantic content
        /// (e.g. `"image finder sunset"`, `"图片 sunset"`, `"微信 发票"`).
        var isMixedFacetSemantic: Bool {
            !inferredFacetTerms.isEmpty && semanticResidualQuery.count >= 2
        }
    }

    private struct TermFacetProposal {
        let termIndex: Int
        let term: SearchQueryTerm
        var predicates: [String]
        var bindings: [DeckSQLManager.SQLFilterBinding]
        var securityExpr: Expression<Bool>?
        var effectiveItemTypes: Set<String>
        var appIdentities: Set<String>
        var dateRange: SearchDateRange?
        var tagIDs: Set<Int>
    }

    func buildSemanticFacetPlan(
        searchQuery: SearchQuery,
        typeFilter: [String]?,
        tagId: Int,
        ruleFilters: SearchRuleFilters,
        ruleFilterClause: DeckSQLManager.SQLFilterClause?,
        securityMode: Bool
    ) async -> SemanticFacetPlan {
        func emptyPlan() -> SemanticFacetPlan {
            SemanticFacetPlan(
                inferredFacetTerms: [],
                inferredSQLFilter: nil,
                combinedVecFilter: ruleFilterClause,
                inferredSecurityFilterExpr: nil,
                semanticResidualQuery: "",
                allowsSingleTermZeroHitSemanticFallback: false
            )
        }

        // A type noun alone can describe either the item type or the text's subject.
        guard !searchQuery.isEmpty, !searchQuery.isSingleTypeHint else {
            return emptyPlan()
        }

        let exactAppMatches: [Int: DeckSQLManager.TermAppMatch]
        if !ruleFilters.appNames.isEmpty {
            exactAppMatches = [:]
        } else {
            exactAppMatches = await sqlManager.resolveExactAppFacetMatches(
                for: searchQuery.terms,
                securityMode: securityMode
            )
        }

        let allowedItemTypes = Self.explicitAllowedItemTypes(typeFilter: typeFilter, ruleFilters: ruleFilters)
        let excludedItemTypes = Self.explicitExcludedItemTypes(ruleFilters: ruleFilters)
        let hasFileOrImageContext = searchQuery.hasFileOrImageContext

        var proposals: [Int: TermFacetProposal] = [:]
        for (idx, term) in searchQuery.terms.enumerated() {
            guard !term.isQuoted else { continue }

            var termPredicates: [String] = []
            var termBindings: [DeckSQLManager.SQLFilterBinding] = []
            var termSecurityExpr: Expression<Bool>?
            var effectiveItemTypes: Set<String> = []
            var appIdentities: Set<String> = []
            var matchedDateRange: SearchDateRange?
            var matchedTagIDs: Set<Int> = []

            func appendSecurityOr(_ expr: Expression<Bool>) {
                termSecurityExpr = termSecurityExpr.map { $0 || expr } ?? expr
            }

            let hints = term.facetHints
            if !hints.itemTypes.isEmpty {
                let compatible = hints.itemTypes.filter { itemType in
                    !excludedItemTypes.contains(itemType)
                        && (allowedItemTypes == nil || allowedItemTypes!.contains(itemType))
                }
                if !compatible.isEmpty {
                    let placeholders = Array(repeating: "?", count: compatible.count).joined(separator: ",")
                    termPredicates.append("item_type IN (\(placeholders))")
                    for type in compatible { termBindings.append(.string(type)) }
                    appendSecurityOr(compatible.contains(Col.itemType))
                    effectiveItemTypes.formUnion(compatible)
                }
            }

            if hints.matchesFileURLPasteboard {
                let fileDisallowed = ruleFilters.excludeTypes.contains(.file)
                    || (allowedItemTypes != nil && !allowedItemTypes!.contains("file") && !allowedItemTypes!.contains("image"))
                if !fileDisallowed {
                    termPredicates.append("type = ?")
                    termBindings.append(.string(SearchQuery.fileURLPasteboardType))
                    appendSecurityOr(Col.type == SearchQuery.fileURLPasteboardType)
                    // Finder image files are stored as type='public.file-url' with item_type='image'.
                    effectiveItemTypes.insert("file")
                    effectiveItemTypes.insert("image")
                }
            }

            let isFileExtensionOnlyHint = hints.pasteboardTypes.isEmpty
                && hints.itemTypes.isEmpty
                && !hints.fileExtensions.isEmpty
            let allowFormatFacet = (!hints.pasteboardTypes.isEmpty || !hints.fileExtensions.isEmpty)
                && (!isFileExtensionOnlyHint || hasFileOrImageContext)
            if allowFormatFacet,
               Self.isFormatHintCompatible(
                   hints: hints,
                   allowedItemTypes: allowedItemTypes,
                   excludedItemTypes: excludedItemTypes
               ) {
                // A format can conflict with another inferred type just like an explicit type can.
                // Keep actual type hints (RTF, for example) more specific than the generic file path.
                if hints.itemTypes.isEmpty {
                    effectiveItemTypes.formUnion(["file", "image"])
                }
                if !hints.pasteboardTypes.isEmpty {
                    let placeholders = Array(repeating: "?", count: hints.pasteboardTypes.count).joined(separator: ",")
                    termPredicates.append("type IN (\(placeholders))")
                    for pbType in hints.pasteboardTypes { termBindings.append(.string(pbType)) }
                    appendSecurityOr(hints.pasteboardTypes.contains(Col.type))
                }
                let extensions: [String]
                if !hints.fileExtensions.isEmpty {
                    extensions = hints.fileExtensions
                } else {
                    let rawExt = term.lowercased.hasPrefix(".") ? String(term.lowercased.dropFirst()) : term.lowercased
                    extensions = rawExt.isEmpty ? [] : [rawExt]
                }
                if !extensions.isEmpty {
                    if !securityMode {
                        var extPredicates: [String] = []
                        var extBindings: [DeckSQLManager.SQLFilterBinding] = [.string(SearchQuery.fileURLPasteboardType)]
                        for ext in extensions {
                            extPredicates.append("search_text LIKE ? ESCAPE '\\'")
                            extPredicates.append("search_text LIKE ? ESCAPE '\\'")
                            extBindings.append(.string("%.\(ext)"))
                            extBindings.append(.string("%.\(ext)\n%"))
                        }
                        termPredicates.append("(type = ? AND (\(extPredicates.joined(separator: " OR "))))")
                        termBindings.append(contentsOf: extBindings)
                    } else {
                        // In Security Mode `search_text` is encrypted; keep `public.file-url` rows
                        // eligible in both `inferredSQLFilter` and `inferredSecurityFilterExpr`.
                        termPredicates.append("type = ?")
                        termBindings.append(.string(SearchQuery.fileURLPasteboardType))
                        appendSecurityOr(Col.type == SearchQuery.fileURLPasteboardType)
                    }
                }
            }

            if hints.matchesLAN, !ruleFilters.excludeTypes.contains(.lan) {
                termPredicates.append("received_from_lan = 1")
                appendSecurityOr(Col.receivedFromLan == true)
            }

            if !hints.matchingTagIDs.isEmpty {
                let compatibleTags = tagId == -1
                    ? hints.matchingTagIDs
                    : hints.matchingTagIDs.filter { $0 == tagId }
                if !compatibleTags.isEmpty {
                    let placeholders = Array(repeating: "?", count: compatibleTags.count).joined(separator: ",")
                    termPredicates.append("tag_id IN (\(placeholders))")
                    for id in compatibleTags { termBindings.append(.int(id)) }
                    appendSecurityOr(compatibleTags.contains(Col.tagId))
                    matchedTagIDs.formUnion(compatibleTags)
                }
            }

            if let range = hints.dateRange, ruleFilters.dateIntervals.isEmpty {
                termPredicates.append("(timestamp >= ? AND timestamp < ?)")
                termBindings.append(.int64(range.startTimestamp))
                termBindings.append(.int64(range.endTimestamp))
                appendSecurityOr((Col.ts >= range.startTimestamp) && (Col.ts < range.endTimestamp))
                matchedDateRange = range
            }

            if ruleFilters.appNames.isEmpty, let appMatch = exactAppMatches[idx] {
                let filteredPaths = appMatch.appPaths.filter { path in
                    !Self.isAppExcluded(appName: "", appPath: path, excludedApps: ruleFilters.appNamesExclude)
                }
                let filteredNames = securityMode ? [] : appMatch.appNames.filter { name in
                    !Self.isAppExcluded(appName: name, appPath: "", excludedApps: ruleFilters.appNamesExclude)
                }
                if !filteredPaths.isEmpty {
                    let placeholders = Array(repeating: "?", count: filteredPaths.count).joined(separator: ",")
                    termPredicates.append("app_path IN (\(placeholders))")
                    for path in filteredPaths {
                        termBindings.append(.string(path))
                        appIdentities.insert("p:\(path.lowercased())")
                    }
                    appendSecurityOr(filteredPaths.contains(Col.appPath))
                }
                if !filteredNames.isEmpty {
                    let placeholders = Array(repeating: "?", count: filteredNames.count).joined(separator: ",")
                    termPredicates.append("app_name IN (\(placeholders))")
                    for name in filteredNames {
                        termBindings.append(.string(name))
                        appIdentities.insert("n:\(name.lowercased())")
                    }
                }
            }

            if !termPredicates.isEmpty {
                proposals[idx] = TermFacetProposal(
                    termIndex: idx,
                    term: term,
                    predicates: termPredicates,
                    bindings: termBindings,
                    securityExpr: termSecurityExpr,
                    effectiveItemTypes: effectiveItemTypes,
                    appIdentities: appIdentities,
                    dateRange: matchedDateRange,
                    tagIDs: matchedTagIDs
                )
            }
        }

        // Drop mutually incompatible facet categories within the same query (e.g. "color code",
        // "image link", "finder safari", "today yesterday") back to content terms so unsatisfiable
        // conjunctions never block semantic search.
        let conflictingIndices = Self.conflictingProposalIndices(proposals.values)
        for idx in conflictingIndices {
            proposals.removeValue(forKey: idx)
        }

        var inferredFacetTerms: [SearchQueryTerm] = []
        var inferredPredicates: [String] = []
        var inferredBindings: [DeckSQLManager.SQLFilterBinding] = []
        var securityExpr: Expression<Bool>?
        var residualTokens: [SearchQueryTerm] = []

        for (idx, term) in searchQuery.terms.enumerated() {
            if let proposal = proposals[idx] {
                inferredFacetTerms.append(proposal.term)
                inferredPredicates.append("(\(proposal.predicates.joined(separator: " OR ")))")
                inferredBindings.append(contentsOf: proposal.bindings)
                if let termSecurityExpr = proposal.securityExpr {
                    securityExpr = securityExpr.map { $0 && termSecurityExpr } ?? termSecurityExpr
                }
            } else {
                residualTokens.append(term)
            }
        }

        guard !inferredFacetTerms.isEmpty else {
            return emptyPlan()
        }
        // A type noun in prose ("recover missing pictures") can describe the subject.
        if inferredFacetTerms.count == 1, !inferredFacetTerms[0].facetHints.itemTypes.isEmpty,
           residualTokens.count(where: { $0.raw.count >= 2 }) >= 2 {
            return emptyPlan()
        }

        let inferredSQLFilter = DeckSQLManager.SQLFilterClause(
            predicates: inferredPredicates,
            bindings: inferredBindings
        )

        let combinedVecFilter: DeckSQLManager.SQLFilterClause
        if let ruleFilterClause, !ruleFilterClause.isEmpty {
            combinedVecFilter = DeckSQLManager.SQLFilterClause(
                predicates: ruleFilterClause.predicates + inferredSQLFilter.predicates,
                bindings: ruleFilterClause.bindings + inferredSQLFilter.bindings
            )
        } else {
            combinedVecFilter = inferredSQLFilter
        }

        // A one-letter filename constraint must survive adding another keyword.
        let requiresFilenameMatch = hasFileOrImageContext && residualTokens.contains {
            SearchQueryMatcher.isUnquotedSingleASCIIAlnum($0, isMultiTerm: searchQuery.isMultiTerm)
        }
        let meaningfulResidual = requiresFilenameMatch ? "" : residualTokens.map(\.raw).filter { $0.count >= 2 }.joined(separator: " ")

        let allowsSingleTermFallback: Bool
        if searchQuery.terms.count == 1,
           inferredFacetTerms.count == 1,
           meaningfulResidual.isEmpty {
            let hints = inferredFacetTerms[0].facetHints
            allowsSingleTermFallback = hints.dateRange == nil
                && hints.pasteboardTypes.isEmpty
                && hints.fileExtensions.isEmpty
                && !hints.matchesLAN
                && hints.matchingTagIDs.isEmpty
        } else {
            allowsSingleTermFallback = false
        }

        return SemanticFacetPlan(
            inferredFacetTerms: inferredFacetTerms,
            inferredSQLFilter: inferredSQLFilter,
            combinedVecFilter: combinedVecFilter,
            inferredSecurityFilterExpr: securityExpr,
            semanticResidualQuery: meaningfulResidual,
            allowsSingleTermZeroHitSemanticFallback: allowsSingleTermFallback
        )
    }

    private static func conflictingProposalIndices<C: Collection>(
        _ proposals: C
    ) -> Set<Int> where C.Element == TermFacetProposal {
        var conflicting: Set<Int> = []

        // 1. Disjoint itemType facets (e.g. "color code", "image link", "text file").
        let typeProposals = proposals.filter { !$0.effectiveItemTypes.isEmpty }
        if typeProposals.count >= 2 {
            var intersection = typeProposals[0].effectiveItemTypes
            for proposal in typeProposals.dropFirst() {
                intersection.formIntersection(proposal.effectiveItemTypes)
            }
            if intersection.isEmpty {
                for proposal in typeProposals { conflicting.insert(proposal.termIndex) }
            }
        }

        // 2. Disjoint app facets (e.g. "finder safari").
        let appProposals = proposals.filter { !$0.appIdentities.isEmpty }
        if appProposals.count >= 2 {
            var intersection = appProposals[0].appIdentities
            for proposal in appProposals.dropFirst() {
                intersection.formIntersection(proposal.appIdentities)
            }
            if intersection.isEmpty {
                for proposal in appProposals { conflicting.insert(proposal.termIndex) }
            }
        }

        // 3. Disjoint date ranges (e.g. "today yesterday").
        let dateProposals = proposals.filter { $0.dateRange != nil }
        if dateProposals.count >= 2 {
            var maxStart = Int64.min
            var minEnd = Int64.max
            for proposal in dateProposals {
                if let range = proposal.dateRange {
                    maxStart = max(maxStart, range.startTimestamp)
                    minEnd = min(minEnd, range.endTimestamp)
                }
            }
            if maxStart >= minEnd {
                for proposal in dateProposals { conflicting.insert(proposal.termIndex) }
            }
        }

        // 4. Disjoint tag facets.
        let tagProposals = proposals.filter { !$0.tagIDs.isEmpty }
        if tagProposals.count >= 2 {
            var intersection = tagProposals[0].tagIDs
            for proposal in tagProposals.dropFirst() {
                intersection.formIntersection(proposal.tagIDs)
            }
            if intersection.isEmpty {
                for proposal in tagProposals { conflicting.insert(proposal.termIndex) }
            }
        }

        return conflicting
    }

    private static func explicitAllowedItemTypes(
        typeFilter: [String]?,
        ruleFilters: SearchRuleFilters
    ) -> Set<String>? {
        var allowed: Set<String>? = nil
        if let typeFilter, !typeFilter.isEmpty {
            allowed = Set(typeFilter)
        }
        if !ruleFilters.includeTypes.isEmpty {
            var fromRules: Set<String> = []
            var restrictsItemType = false
            for ruleType in ruleFilters.includeTypes {
                switch ruleType {
                case .image:
                    fromRules.insert("image")
                    restrictsItemType = true
                case .code:
                    fromRules.insert("code")
                    restrictsItemType = true
                case .url:
                    fromRules.insert("url")
                    restrictsItemType = true
                case .file:
                    fromRules.insert("file")
                    restrictsItemType = true
                case .text:
                    fromRules.insert("text")
                    fromRules.insert("richText")
                    restrictsItemType = true
                case .color:
                    fromRules.insert("color")
                    restrictsItemType = true
                case .lan:
                    break
                }
            }
            if restrictsItemType {
                allowed = allowed.map { $0.intersection(fromRules) } ?? fromRules
            }
        }
        return allowed
    }

    private static func explicitExcludedItemTypes(ruleFilters: SearchRuleFilters) -> Set<String> {
        var excluded: Set<String> = []
        for ruleType in ruleFilters.excludeTypes {
            switch ruleType {
            case .image: excluded.insert("image")
            case .code: excluded.insert("code")
            case .url: excluded.insert("url")
            case .file: excluded.insert("file")
            case .text:
                excluded.insert("text")
                excluded.insert("richText")
            case .color: excluded.insert("color")
            case .lan: break
            }
        }
        return excluded
    }

    private static func isFormatHintCompatible(
        hints: SearchFacetHints,
        allowedItemTypes: Set<String>?,
        excludedItemTypes: Set<String>
    ) -> Bool {
        let imagePasteboards: Set<String> = [
            "public.png", "public.jpeg", "public.tiff", "com.compuserve.gif",
            "public.heic", "public.heif", "org.webmproject.webp", "com.microsoft.bmp"
        ]
        if !hints.pasteboardTypes.isEmpty,
           hints.pasteboardTypes.allSatisfy({ imagePasteboards.contains($0) }) {
            if excludedItemTypes.contains("image") && excludedItemTypes.contains("file") {
                return false
            }
            if let allowedItemTypes, !allowedItemTypes.contains("image") && !allowedItemTypes.contains("file") {
                return false
            }
            return true
        }
        if hints.pasteboardTypes.contains("public.rtf")
            || hints.pasteboardTypes.contains("com.apple.flat-rtfd")
            || hints.pasteboardTypes.contains("com.apple.rtfd") {
            if excludedItemTypes.contains("richText") { return false }
            if let allowedItemTypes, !allowedItemTypes.contains("richText") { return false }
            return true
        }
        if let allowedItemTypes, !allowedItemTypes.contains("file") && !allowedItemTypes.contains("image") {
            return false
        }
        return true
    }

    private static func isAppExcluded(
        appName: String,
        appPath: String,
        excludedApps: [String]
    ) -> Bool {
        guard !excludedApps.isEmpty else { return false }
        let bundleName = appPath.isEmpty ? "" : SearchQuery.appBundleName(from: appPath)
        for excluded in excludedApps {
            let q = SearchRuleParser.normalizeAppQuery(excluded)
            guard !q.withSpaces.isEmpty else { continue }
            for target in [appName, bundleName] where !target.isEmpty {
                let norm = SearchRuleParser.normalizeAppName(target)
                if norm.withSpaces == q.withSpaces || norm.noSpaces == q.noSpaces
                    || norm.withSpaces.contains(q.withSpaces) || norm.noSpaces.contains(q.noSpaces) {
                    return true
                }
                if SearchAppAliases.sharesGroup(excluded, target) {
                    return true
                }
            }
            if SearchAppAliases.matches(query: excluded, appName: appName, bundleName: bundleName) {
                return true
            }
        }
        return false
    }
}
