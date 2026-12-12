// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated struct SearchCandidate: Sendable {
    let title: String
    let text: String
    let appName: String
    let appPath: String
    let itemType: String
    let pasteboardType: String
    let tagId: Int
    let receivedFromLAN: Bool
    let timestamp: Int64

    init(
        title: String,
        text: String,
        appName: String,
        appPath: String = "",
        itemType: String = "",
        pasteboardType: String = "",
        tagId: Int = -1,
        receivedFromLAN: Bool = false,
        timestamp: Int64 = 0
    ) {
        self.title = title
        self.text = text
        self.appName = appName
        self.appPath = appPath
        self.itemType = itemType
        self.pasteboardType = pasteboardType
        self.tagId = tagId
        self.receivedFromLAN = receivedFromLAN
        self.timestamp = timestamp
    }
}

nonisolated struct SearchMatchScore: Comparable, Sendable {
    /// 3 = contiguous literal phrase match (or direct lexical match for a single term)
    /// 2 = all-terms literal/facet match (or facet-only match for a single term)
    /// 1 = all-terms fuzzy/mixed match
    let tier: Int
    let totalScore: Int

    static func < (lhs: SearchMatchScore, rhs: SearchMatchScore) -> Bool {
        if lhs.tier != rhs.tier {
            return lhs.tier < rhs.tier
        }
        return lhs.totalScore < rhs.totalScore
    }
}

/// Evaluates a `SearchQuery` against clipboard candidates across title, filename,
/// content, app name, `.app` bundle name, item type, pasteboard format, tags, and dates.
nonisolated enum SearchQueryMatcher {
    struct PreparedTerm: Sendable {
        let term: SearchQueryTerm
        let asciiBytes: [UInt8]?
        let asciiTable: [Int]
        let asciiNoSpaceBytes: [UInt8]?
        let asciiNoSpaceTable: [Int]
        let formatExtension: String
        let aliasGroups: [Int]
        var hasAppAlias: Bool { !aliasGroups.isEmpty }
        let fusePattern: FuseSearch.Pattern

        init(_ term: SearchQueryTerm) {
            self.term = term
            self.aliasGroups = term.isQuoted ? [] : SearchAppAliases.groupIndices(forQuery: term.multiWordAppAlias ?? term.raw)
            if let bytes = SearchQueryMatcher.loweredASCIIBytes(term.raw), !bytes.isEmpty {
                self.asciiBytes = bytes
                self.asciiTable = SearchQueryMatcher.kmpTable(bytes)
            } else {
                self.asciiBytes = nil
                self.asciiTable = []
            }
            if term.normalizedNoSpaces.count >= 3,
               let noSpaceBytes = SearchQueryMatcher.loweredASCIIBytes(term.normalizedNoSpaces),
               !noSpaceBytes.isEmpty {
                self.asciiNoSpaceBytes = noSpaceBytes
                self.asciiNoSpaceTable = SearchQueryMatcher.kmpTable(noSpaceBytes)
            } else {
                self.asciiNoSpaceBytes = nil
                self.asciiNoSpaceTable = []
            }
            if term.lowercased.hasPrefix(".") {
                self.formatExtension = String(term.lowercased.dropFirst())
            } else {
                self.formatExtension = term.lowercased
            }
            self.fusePattern = FuseSearch.Pattern(lowercased: term.lowercased)
        }
    }

    struct PreparedQuery: Sendable {
        let query: SearchQuery
        let terms: [PreparedTerm]
        let filenameConstraint: (stem: Int, format: Int, remaining: [PreparedTerm])?
        let singleTermExpandsAlias: Bool
        let phrase: String
        let phraseASCIIBytes: [UInt8]?
        let phraseASCIITable: [Int]

        init(_ query: SearchQuery) {
            self.query = query
            let terms = query.terms.map(PreparedTerm.init)
            self.terms = terms
            self.singleTermExpandsAlias = terms.count == 1 && !terms[0].term.isQuoted &&
                (!terms[0].term.facetHints.fileExtensions.isEmpty || terms[0].hasAppAlias)
            if let constraint = query.filenameConstraint,
               let stem = query.terms.firstIndex(of: constraint.stem),
               let format = query.terms.firstIndex(of: constraint.format) {
                let remaining = terms.indices.compactMap { $0 == stem || $0 == format ? nil : terms[$0] }
                self.filenameConstraint = (stem, format, remaining)
            } else {
                self.filenameConstraint = nil
            }
            self.phrase = query.contiguousPhrase
            if let bytes = SearchQueryMatcher.loweredASCIIBytes(phrase), !bytes.isEmpty {
                self.phraseASCIIBytes = bytes
                self.phraseASCIITable = SearchQueryMatcher.kmpTable(bytes)
            } else {
                self.phraseASCIIBytes = nil
                self.phraseASCIITable = []
            }
        }
    }

    private enum SubstringMatch: Int, Comparable {
        case noMatch = 0
        case interior = 1
        case boundary = 2
        case prefix = 3
        case exact = 4

        static func < (lhs: SubstringMatch, rhs: SubstringMatch) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    // MARK: - Public Evaluation API

    static func evaluateLiteral(
        _ prepared: PreparedQuery,
        against candidate: SearchCandidate
    ) -> SearchMatchScore? {
        guard !prepared.terms.isEmpty else { return nil }

        let bundleName = SearchQuery.appBundleName(from: candidate.appPath)

        // Single quoted phrase: strict contiguous literal match only, no facet expansion.
        if prepared.query.isSingleQuotedPhrase {
            guard let score = contiguousPhraseScore(prepared, candidate: candidate, bundleName: bundleName) else {
                return nil
            }
            return SearchMatchScore(tier: 3, totalScore: score)
        }

        // Single unquoted term: direct lexical hits sit in tier 3, facet-only hits in tier 2.
        if prepared.terms.count == 1 {
            let term = prepared.terms[0]
            let fileParts = SearchQuery.splitFileSearchText(candidate.text, pasteboardType: candidate.pasteboardType)
            if let lexical = directLexicalScore(
                for: term,
                candidate: candidate,
                bundleName: bundleName,
                fileParts: fileParts,
                isMultiTerm: false
            ) {
                return singleTermScore(prepared, candidate, bundleName, lexical)
            }
            if term.hasAppAlias, SearchAppAliases.matches(queryGroups: term.aliasGroups, appName: candidate.appName, bundleName: bundleName) {
                return SearchMatchScore(tier: 2, totalScore: 76)
            }
            if let facet = facetScore(for: term, candidate: candidate) {
                return SearchMatchScore(tier: 2, totalScore: facet)
            }
            return nil
        }

        // Multi-term query: check contiguous phrase bonus first (tier 3), otherwise require all terms (tier 2).
        if let phraseScore = contiguousPhraseScore(prepared, candidate: candidate, bundleName: bundleName) {
            return SearchMatchScore(tier: 3, totalScore: phraseScore)
        }

        let fileParts = SearchQuery.splitFileSearchText(candidate.text, pasteboardType: candidate.pasteboardType)
        guard let (filenameScore, remaining) = scoreFilenameConstraint(prepared, candidate, fileParts.fileNames) else {
            return nil
        }
        var total = filenameScore
        for term in remaining {
            guard let termScore = literalOrFacetScore(
                for: term,
                candidate: candidate,
                bundleName: bundleName,
                fileParts: fileParts,
                isMultiTerm: true
            ) else {
                return nil
            }
            total += termScore
        }
        return SearchMatchScore(tier: 2, totalScore: total)
    }

    static func evaluateFuzzy(
        _ prepared: PreparedQuery,
        against candidate: SearchCandidate,
        fuse: FuseSearch,
        lowercasedText: String? = nil,
        allowMultipleFuzzyTerms: Bool = true
    ) -> SearchMatchScore? {
        guard !prepared.terms.isEmpty else { return nil }

        let bundleName = SearchQuery.appBundleName(from: candidate.appPath)

        if prepared.query.isSingleQuotedPhrase {
            guard let score = contiguousPhraseScore(prepared, candidate: candidate, bundleName: bundleName) else {
                return nil
            }
            return SearchMatchScore(tier: 3, totalScore: score)
        }

        let fileParts = SearchQuery.splitFileSearchText(candidate.text, pasteboardType: candidate.pasteboardType)
        let isMultiTerm = prepared.terms.count > 1

        if isMultiTerm,
           let phraseScore = contiguousPhraseScore(prepared, candidate: candidate, bundleName: bundleName) {
            return SearchMatchScore(tier: 3, totalScore: phraseScore)
        }

        guard let (filenameScore, remaining) = scoreFilenameConstraint(prepared, candidate, fileParts.fileNames) else {
            return nil
        }
        var total = filenameScore
        var usedFuzzy = false
        var cachedLowerText: String? = lowercasedText

        for term in remaining {
            if let direct = directLexicalScore(
                for: term,
                candidate: candidate,
                bundleName: bundleName,
                fileParts: fileParts,
                isMultiTerm: isMultiTerm
            ) {
                if !isMultiTerm { return singleTermScore(prepared, candidate, bundleName, direct) }
                total += direct
                continue
            }
            if !isMultiTerm, term.hasAppAlias,
               SearchAppAliases.matches(queryGroups: term.aliasGroups, appName: candidate.appName, bundleName: bundleName) {
                return SearchMatchScore(tier: 2, totalScore: 76)
            }
            if let facet = facetScore(for: term, candidate: candidate) {
                total += facet
                continue
            }
            guard !term.term.isQuoted else { return nil }
            // In keyword mode, two independent subsequence guesses often match unrelated
            // prose. Allow several typos only when the original phrase also matches in order.
            if usedFuzzy && !allowMultipleFuzzyTerms {
                guard !prepared.terms.contains(where: { $0.term.isQuoted }) else { return nil }
                let pattern = FuseSearch.Pattern(lowercased: prepared.phrase.lowercased())
                func matchesPhrase(_ text: String) -> Bool {
                    fuse.searchLowercased(pattern, in: text.lowercased(), includeRanges: false) != nil
                }
                // extraText is the full body for ordinary items and excludes paths for file URLs.
                guard fileParts.fileNames.contains(where: matchesPhrase) || matchesPhrase(fileParts.extraText) ||
                      matchesPhrase(candidate.title) || matchesPhrase(candidate.appName) else { return nil }
            }
            guard let fuzzy = fuzzyTermScore(
                for: term,
                candidate: candidate,
                bundleName: bundleName,
                fileParts: fileParts,
                isMultiTerm: isMultiTerm,
                fuse: fuse,
                cachedLowerText: &cachedLowerText
            ) else {
                return nil
            }
            usedFuzzy = true
            total += fuzzy
        }

        if usedFuzzy {
            return SearchMatchScore(tier: 1, totalScore: total)
        }
        return SearchMatchScore(tier: 2, totalScore: total)
    }

    /// In multi-term faceted queries, unquoted 1-char ASCII alphanumeric tokens (such as `a` in
    /// `image finder a png`) must not match solely via `fileParts.parentPaths` (e.g. `/Users/example/Downloads/b9999.png`).
    /// Longer tokens (`downloads`, `desktop`), path tokens containing `/`, quoted tokens, and
    /// single-term queries continue to match parent paths normally.
    static func allowsParentPathMatch(for term: SearchQueryTerm, isMultiTerm: Bool) -> Bool {
        !isUnquotedSingleASCIIAlnum(term, isMultiTerm: isMultiTerm)
    }

    /// In multi-term faceted queries, unquoted 1-char ASCII alphanumeric tokens (such as `a` in
    /// `image safari a png` or `r` in `image finder r png`) must not substring-match app names
    /// (`Safari`, `Finder`, `WeChat`); only exact 1-char app names (such as `X`) match.
    static func allowsAppSubstringMatch(for term: SearchQueryTerm, isMultiTerm: Bool) -> Bool {
        !isUnquotedSingleASCIIAlnum(term, isMultiTerm: isMultiTerm)
    }

    static func isUnquotedSingleASCIIAlnum(_ term: SearchQueryTerm, isMultiTerm: Bool) -> Bool {
        guard isMultiTerm, !term.isQuoted else { return false }
        let raw = term.raw
        guard raw.utf8.count == 1, let byte = raw.utf8.first else { return false }
        return (byte >= 48 && byte <= 57)
            || (byte >= 65 && byte <= 90)
            || (byte >= 97 && byte <= 122)
    }

    /// Returns true when `candidate` satisfies every inferred facet/app term stripped from a
    /// Hybrid/Semantic query (type, format/extension, tag, date, LAN, or exact/alias app match).
    static func satisfiesAllInferredFacets(
        _ terms: [PreparedTerm],
        against candidate: SearchCandidate
    ) -> Bool {
        guard !terms.isEmpty else { return false }
        let bundleName = SearchQuery.appBundleName(from: candidate.appPath)
        let fileParts = SearchQuery.splitFileSearchText(candidate.text, pasteboardType: candidate.pasteboardType)
        for prepared in terms {
            guard !prepared.term.isQuoted else { return false }
            if facetScore(for: prepared, candidate: candidate) != nil {
                continue
            }
            if matchesFormatExtension(for: prepared, fileNames: fileParts.fileNames) {
                continue
            }
            if matchesExactOrAliasApp(for: prepared, appName: candidate.appName, bundleName: bundleName) {
                continue
            }
            return false
        }
        return true
    }

    // MARK: - Scoring Components

    /// Keep extension and app aliases behind literal text, as in the direct SQL search.
    private static func singleTermScore(
        _ prepared: PreparedQuery, _ candidate: SearchCandidate, _ bundleName: String, _ score: Int
    ) -> SearchMatchScore {
        let expanded = prepared.singleTermExpandsAlias &&
            contiguousPhraseScore(prepared, candidate: candidate, bundleName: bundleName) == nil
        return SearchMatchScore(tier: expanded ? 2 : 3, totalScore: score)
    }

    /// A short filename stem and its format must come from the same file. Neither OCR,
    /// a parent folder nor a different file on the same pasteboard should inflate their score.
    private static func scoreFilenameConstraint(
        _ prepared: PreparedQuery, _ candidate: SearchCandidate, _ names: [String]
    ) -> (Int, [PreparedTerm])? {
        guard let constraint = prepared.filenameConstraint, candidate.pasteboardType == SearchQuery.fileURLPasteboardType else {
            return (0, prepared.terms)
        }
        let format = prepared.terms[constraint.format]
        let stem = prepared.terms[constraint.stem]
        var best: Int?
        for name in names {
            guard let dot = name.lastIndex(of: "."), dot > name.startIndex else { continue }
            let ext = name[name.index(after: dot)...].lowercased()
            let exact = ext == format.formatExtension
            guard exact || format.term.facetHints.fileExtensions.contains(ext),
                  let score = fileComponentScore(for: stem, in: String(name[..<dot]), exact: 90) else { continue }
            best = max(best ?? 0, score + (exact ? 84 : 82))
        }
        guard let best else { return nil }
        return (best, constraint.remaining)
    }

    private static func contiguousPhraseScore(
        _ prepared: PreparedQuery,
        candidate: SearchCandidate,
        bundleName: String
    ) -> Int? {
        var best: Int?
        func record(_ value: Int) {
            best = max(best ?? value, value)
        }

        if !candidate.title.isEmpty {
            let match = matchSubstring(
                needle: prepared.phrase,
                asciiBytes: prepared.phraseASCIIBytes,
                asciiTable: prepared.phraseASCIITable,
                in: candidate.title
            )
            switch match {
            case .exact: record(100)
            case .prefix, .boundary: record(90)
            case .interior: record(82)
            case .noMatch: break
            }
        }

        if !candidate.appName.isEmpty {
            let match = matchSubstring(
                needle: prepared.phrase,
                asciiBytes: prepared.phraseASCIIBytes,
                asciiTable: prepared.phraseASCIITable,
                in: candidate.appName
            )
            switch match {
            case .exact: record(80)
            case .prefix, .boundary: record(74)
            case .interior: record(64)
            case .noMatch: break
            }
        }

        if !bundleName.isEmpty, bundleName != candidate.appName {
            let match = matchSubstring(
                needle: prepared.phrase,
                asciiBytes: prepared.phraseASCIIBytes,
                asciiTable: prepared.phraseASCIITable,
                in: bundleName
            )
            switch match {
            case .exact: record(80)
            case .prefix, .boundary: record(74)
            case .interior: record(64)
            case .noMatch: break
            }
        }

        if !candidate.text.isEmpty {
            let match = matchSubstring(
                needle: prepared.phrase,
                asciiBytes: prepared.phraseASCIIBytes,
                asciiTable: prepared.phraseASCIITable,
                in: candidate.text
            )
            if match != .noMatch, prepared.filenameConstraint != nil,
               candidate.pasteboardType == SearchQuery.fileURLPasteboardType,
               !foldedFileTextContains(prepared.phrase, in: candidate.text) { return best }
            switch match {
            case .exact: record(94)
            case .prefix, .boundary: record(70)
            case .interior: record(52)
            case .noMatch: break
            }
        }

        return best
    }

    private static func literalOrFacetScore(
        for prepared: PreparedTerm,
        candidate: SearchCandidate,
        bundleName: String,
        fileParts: (fileNames: [String], parentPaths: [String], extraText: String),
        isMultiTerm: Bool
    ) -> Int? {
        if let direct = directLexicalScore(
            for: prepared,
            candidate: candidate,
            bundleName: bundleName,
            fileParts: fileParts,
            isMultiTerm: isMultiTerm
        ) {
            return direct
        }
        return facetScore(for: prepared, candidate: candidate)
    }

    private static func directLexicalScore(
        for prepared: PreparedTerm,
        candidate: SearchCandidate,
        bundleName: String,
        fileParts: (fileNames: [String], parentPaths: [String], extraText: String),
        isMultiTerm: Bool
    ) -> Int? {
        var best: Int?
        func record(_ value: Int) {
            best = max(best ?? value, value)
        }

        // 1. Custom title
        if !candidate.title.isEmpty {
            let match = matchSubstring(
                needle: prepared.term.raw,
                asciiBytes: prepared.asciiBytes,
                asciiTable: prepared.asciiTable,
                in: candidate.title
            )
            switch match {
            case .exact: record(100)
            case .prefix, .boundary: record(90)
            case .interior: record(82)
            case .noMatch: break
            }
        }

        // 2. Filenames (for Finder / file-URL items)
        if !fileParts.fileNames.isEmpty {
            for name in fileParts.fileNames {
                if let score = fileNameScore(for: prepared, fileName: name) {
                    record(score)
                }
            }
        }

        // 3. App name, `.app` bundle stem, and bidirectional canonical app aliases
        let allowAppSubstring = allowsAppSubstringMatch(for: prepared.term, isMultiTerm: isMultiTerm)
        if !candidate.appName.isEmpty,
           let score = appScore(for: prepared, appText: candidate.appName, allowSubstring: allowAppSubstring) {
            record(score)
        }
        if !bundleName.isEmpty,
           bundleName != candidate.appName, bundleName.caseInsensitiveCompare(candidate.appName) != .orderedSame,
           let score = appScore(for: prepared, appText: bundleName, allowSubstring: allowAppSubstring) {
            record(score)
        }
        if isMultiTerm, prepared.hasAppAlias,
           (best ?? 0) < 76,
           SearchAppAliases.matches(queryGroups: prepared.aliasGroups, appName: candidate.appName, bundleName: bundleName) {
            record(76)
        }

        // 4. Body / OCR text (for file-URL items, keep parent directory matches strictly below filename matches
        //    and prevent unquoted 1-char ASCII alnum tokens in multi-term queries from matching parent folders).
        let allowParentPath = allowsParentPathMatch(for: prepared.term, isMultiTerm: isMultiTerm)
        if !fileParts.fileNames.isEmpty || !fileParts.parentPaths.isEmpty {
            if !fileParts.extraText.isEmpty && (best ?? 0) < 94 {
                let match = matchSubstring(
                    needle: prepared.term.raw,
                    asciiBytes: prepared.asciiBytes,
                    asciiTable: prepared.asciiTable,
                    in: fileParts.extraText
                )
                switch match {
                case .exact: record(94)
                case .prefix, .boundary: record(70)
                case .interior: record(52)
                case .noMatch: break
                }
            }
            if allowParentPath, (best ?? 0) < 58 {
                for parent in fileParts.parentPaths {
                    let match = matchSubstring(
                        needle: prepared.term.raw,
                        asciiBytes: prepared.asciiBytes,
                        asciiTable: prepared.asciiTable,
                        in: parent
                    )
                    switch match {
                    case .exact, .prefix, .boundary: record(58)
                    case .interior: record(50)
                    case .noMatch: break
                    }
                }
            }
            // Fallback for full-path queries such as "Desktop/a1234.png".
            if allowParentPath, best == nil, !candidate.text.isEmpty {
                let match = matchSubstring(
                    needle: prepared.term.raw,
                    asciiBytes: prepared.asciiBytes,
                    asciiTable: prepared.asciiTable,
                    in: candidate.text
                )
                switch match {
                case .exact: record(94)
                case .prefix, .boundary: record(58)
                case .interior: record(50)
                case .noMatch: break
                }
            }
        } else if !candidate.text.isEmpty && (best ?? 0) < 94 {
            let match = matchSubstring(
                needle: prepared.term.raw,
                asciiBytes: prepared.asciiBytes,
                asciiTable: prepared.asciiTable,
                in: candidate.text
            )
            switch match {
            case .exact: record(94)
            case .prefix, .boundary: record(70)
            case .interior: record(52)
            case .noMatch: break
            }
        }

        return best
    }

    private static func fileComponentScore(for prepared: PreparedTerm, in text: String, exact: Int) -> Int? {
        switch matchSubstring(
            needle: prepared.term.raw, asciiBytes: prepared.asciiBytes,
            asciiTable: prepared.asciiTable, in: text
        ) {
        case .exact: return exact
        case .prefix: return 86
        case .boundary: return 78
        case .interior: return 68
        case .noMatch: return nil
        }
    }

    private static func fileNameScore(for prepared: PreparedTerm, fileName: String) -> Int? {
        var best = fileComponentScore(for: prepared, in: fileName, exact: 92)
        // For ASCII, a matching stem or literal extension is also a substring.
        if best == nil, prepared.asciiBytes != nil, prepared.term.facetHints.fileExtensions.isEmpty,
           fileName.utf8.allSatisfy({ $0 < 128 }) { return nil }
        func record(_ value: Int) { best = max(best ?? value, value) }

        if let dotIndex = fileName.lastIndex(of: "."), dotIndex > fileName.startIndex {
            let stem = String(fileName[..<dotIndex])
            let ext = String(fileName[fileName.index(after: dotIndex)...]).lowercased()
            if !ext.isEmpty {
                if ext == prepared.formatExtension {
                    record(84)
                } else if !prepared.term.isQuoted, prepared.term.facetHints.fileExtensions.contains(ext) {
                    record(82)
                }
            }
            if stem.caseInsensitiveCompare(prepared.term.raw) == .orderedSame {
                record(90)
            }
        }

        return best
    }

    private static func appScore(for prepared: PreparedTerm, appText: String, allowSubstring: Bool) -> Int? {
        var best: Int?
        func record(_ value: Int) { best = max(best ?? value, value) }

        let direct = matchSubstring(
            needle: prepared.term.raw,
            asciiBytes: prepared.asciiBytes,
            asciiTable: prepared.asciiTable,
            in: appText
        )
        switch direct {
        case .exact: record(80)
        case .prefix, .boundary:
            if allowSubstring { record(74) }
        case .interior:
            if allowSubstring { record(64) }
        case .noMatch: break
        }

        // Also match space-stripped app names (e.g. "googlechrome" -> "Google Chrome").
        if !prepared.term.isQuoted,
           prepared.term.normalizedNoSpaces.count >= 3,
           appText.contains(where: \.isWhitespace) {
            let compactApp = SearchQuery.removingSpaces(appText)
            let compactMatch = matchSubstring(
                needle: prepared.term.normalizedNoSpaces,
                asciiBytes: prepared.asciiNoSpaceBytes,
                asciiTable: prepared.asciiNoSpaceTable,
                in: compactApp
            )
            switch compactMatch {
            case .exact: record(80)
            case .prefix, .boundary: record(72)
            case .interior: record(62)
            case .noMatch: break
            }
        }

        return best
    }

    private static func facetScore(
        for prepared: PreparedTerm,
        candidate: SearchCandidate
    ) -> Int? {
        let hints = prepared.term.facetHints
        guard !prepared.term.isQuoted, !hints.isEmpty else { return nil }

        if !hints.matchingTagIDs.isEmpty, hints.matchingTagIDs.contains(candidate.tagId) {
            return 48
        }
        if !hints.pasteboardTypes.isEmpty, hints.pasteboardTypes.contains(candidate.pasteboardType) {
            return 46
        }
        if !hints.itemTypes.isEmpty, hints.itemTypes.contains(candidate.itemType) {
            return 44
        }
        if hints.matchesFileURLPasteboard, candidate.pasteboardType == SearchQuery.fileURLPasteboardType {
            return 44
        }
        if hints.matchesLAN, candidate.receivedFromLAN {
            return 44
        }
        if let range = hints.dateRange, range.contains(candidate.timestamp) {
            return 42
        }
        return nil
    }

    private static func matchesFormatExtension(
        for prepared: PreparedTerm,
        fileNames: [String]
    ) -> Bool {
        let hints = prepared.term.facetHints
        guard !fileNames.isEmpty,
              (!hints.pasteboardTypes.isEmpty || !hints.fileExtensions.isEmpty) else {
            return false
        }
        for fileName in fileNames {
            guard let dotIndex = fileName.lastIndex(of: "."), dotIndex > fileName.startIndex else {
                continue
            }
            let ext = String(fileName[fileName.index(after: dotIndex)...]).lowercased()
            if ext == prepared.formatExtension || hints.fileExtensions.contains(ext) {
                return true
            }
        }
        return false
    }

    private static func matchesExactOrAliasApp(
        for prepared: PreparedTerm,
        appName: String,
        bundleName: String
    ) -> Bool {
        if !appName.isEmpty && appName.caseInsensitiveCompare(prepared.term.raw) == .orderedSame {
            return true
        }
        if !bundleName.isEmpty && bundleName.caseInsensitiveCompare(prepared.term.raw) == .orderedSame {
            return true
        }
        if prepared.term.normalizedNoSpaces.count >= 3 {
            if !appName.isEmpty, appName.contains(where: \.isWhitespace),
               SearchQuery.removingSpaces(appName).caseInsensitiveCompare(prepared.term.normalizedNoSpaces) == .orderedSame {
                return true
            }
            if !bundleName.isEmpty, bundleName.contains(where: \.isWhitespace),
               SearchQuery.removingSpaces(bundleName).caseInsensitiveCompare(prepared.term.normalizedNoSpaces) == .orderedSame {
                return true
            }
        }
        return prepared.hasAppAlias && SearchAppAliases.matches(queryGroups: prepared.aliasGroups, appName: appName, bundleName: bundleName)
    }

    private static func fuzzyTermScore(
        for prepared: PreparedTerm,
        candidate: SearchCandidate,
        bundleName: String,
        fileParts: (fileNames: [String], parentPaths: [String], extraText: String),
        isMultiTerm: Bool,
        fuse: FuseSearch,
        cachedLowerText: inout String?
    ) -> Int? {
        var bestFilenameWildcard: Int?
        if !fileParts.fileNames.isEmpty {
            for name in fileParts.fileNames {
                if let wildcardScore = fuzzyFileStemExtensionScore(for: prepared, fileName: name) {
                    bestFilenameWildcard = max(bestFilenameWildcard ?? wildcardScore, wildcardScore)
                }
            }
        }

        var bestFuse: Double?
        func consider(_ text: String) {
            guard !text.isEmpty, bestFuse != 0 else { return }
            if let hit = fuse.searchLowercased(prepared.fusePattern, in: text.lowercased(), includeRanges: false) {
                bestFuse = min(bestFuse ?? hit.score, hit.score)
            }
        }

        consider(candidate.title)
        for name in fileParts.fileNames {
            consider(name)
        }
        if allowsAppSubstringMatch(for: prepared.term, isMultiTerm: isMultiTerm) {
            consider(candidate.appName)
            if !bundleName.isEmpty, bundleName != candidate.appName,
               bundleName.caseInsensitiveCompare(candidate.appName) != .orderedSame {
                consider(bundleName)
            }
        }
        let isFileURL = !fileParts.fileNames.isEmpty || !fileParts.parentPaths.isEmpty
        let allowParentPath = allowsParentPathMatch(for: prepared.term, isMultiTerm: isMultiTerm)
        if isFileURL {
            if bestFuse != 0, !fileParts.extraText.isEmpty {
                consider(fileParts.extraText)
            }
            // Match parent paths separately from filenames so patterns like "a.png" never bridge
            // a character in "/Users/example/" with ".png" in "b9999.png", and rank below filename hits.
            if allowParentPath, bestFilenameWildcard == nil, bestFuse == nil {
                var bestParentFuse: Double?
                for parent in fileParts.parentPaths where !parent.isEmpty {
                    if let hit = fuse.searchLowercased(prepared.fusePattern, in: parent.lowercased(), includeRanges: false) {
                        bestParentFuse = min(bestParentFuse ?? hit.score, hit.score)
                    }
                }
                if let score = bestParentFuse {
                    let clamped = min(1.0, max(0.0, score))
                    return max(1, Int(((1.0 - clamped) * 20.0).rounded()))
                }
            }
        } else if bestFuse != 0, bestFilenameWildcard == nil, !candidate.text.isEmpty {
            let lower: String
            if let existing = cachedLowerText {
                lower = existing
            } else {
                let built = fuse.prepareLowercasedText(candidate.text)
                cachedLowerText = built
                lower = built
            }
            if let hit = fuse.searchLowercased(prepared.fusePattern, in: lower, includeRanges: false) {
                bestFuse = min(bestFuse ?? hit.score, hit.score)
            }
        }

        let fuseScore: Int? = bestFuse.map { score in
            let clamped = min(1.0, max(0.0, score))
            return max(1, Int(((1.0 - clamped) * 40.0).rounded()))
        }
        switch (bestFilenameWildcard, fuseScore) {
        case (let w?, let f?): return max(w, f)
        case (let w?, nil): return w
        case (nil, let f?): return f
        case (nil, nil): return nil
        }
    }

    /// Supports ergonomic stem+extension filename patterns such as `"a.png"` or `"a*.png"`
    /// matching `"a1234.png"` in fuzzy/mixed mode while rejecting unrelated stems or extensions.
    private static func fuzzyFileStemExtensionScore(for prepared: PreparedTerm, fileName: String) -> Int? {
        guard !prepared.term.isQuoted else { return nil }
        let raw = prepared.term.lowercased
        guard let termDot = raw.lastIndex(of: "."),
              termDot > raw.startIndex,
              termDot < raw.index(before: raw.endIndex) else {
            return nil
        }
        let rawStem = String(raw[..<termDot]).replacingOccurrences(of: "*", with: "")
        let termExt = String(raw[raw.index(after: termDot)...])
        guard !rawStem.isEmpty, !termExt.isEmpty else { return nil }

        guard let fileDot = fileName.lastIndex(of: "."),
              fileDot > fileName.startIndex,
              fileDot < fileName.index(before: fileName.endIndex) else {
            return nil
        }
        let fileStem = String(fileName[..<fileDot])
        let fileExt = String(fileName[fileName.index(after: fileDot)...]).lowercased()
        guard !fileExt.isEmpty else { return nil }

        let extMatches: Bool
        if fileExt == termExt {
            extMatches = true
        } else {
            let aliasHints = SearchQuery(termExt).terms.first?.facetHints.fileExtensions ?? []
            extMatches = aliasHints.contains(fileExt)
        }
        guard extMatches else { return nil }

        let stemMatch = matchSubstring(needle: rawStem, asciiBytes: nil, asciiTable: [], in: fileStem)
        switch stemMatch {
        case .exact: return 36
        case .prefix: return 32
        case .boundary: return 26
        case .interior, .noMatch: return nil
        }
    }

    // MARK: - Substring Matching (ASCII KMP Fast Path + Unicode Fallback)

    private static func matchSubstring(
        needle: String,
        asciiBytes: [UInt8]?,
        asciiTable: [Int],
        in haystack: String
    ) -> SubstringMatch {
        guard !needle.isEmpty, !haystack.isEmpty else { return .noMatch }
        if let asciiBytes,
           let fast = asciiMatchKind(asciiBytes, table: asciiTable, in: haystack) {
            return fast
        }
        // Han characters cannot fold to ASCII. Avoid a Foundation search for
        // every English name and path in a query such as "图片 访达 a png".
        if asciiBytes == nil, let first = needle.unicodeScalars.first, first.properties.isIdeographic,
           haystack.utf8.allSatisfy({ $0 < 128 }) { return .noMatch }
        return unicodeMatchKind(needle: needle, in: haystack)
    }

    private static func asciiMatchKind(
        _ needle: [UInt8],
        table: [Int],
        in text: String
    ) -> SubstringMatch? {
        var copy = text
        return copy.withUTF8 { bytes -> SubstringMatch? in
            let count = bytes.count
            guard count >= needle.count else {
                // Still check that every byte is simple ASCII (e.g., "ss" vs "ß").
                for byte in bytes where !FuseSearch.isByteSearchCharacter(byte) {
                    return nil
                }
                return .noMatch
            }

            var matched = 0
            var best: SubstringMatch = .noMatch

            for index in 0..<count {
                let byte = bytes[index]
                guard FuseSearch.isByteSearchCharacter(byte) else { return nil }
                if best == .exact || best == .prefix { continue }

                let lower = (byte >= 65 && byte <= 90) ? (byte &+ 32) : byte
                while matched > 0 && lower != needle[matched] {
                    matched = table[matched - 1]
                }
                if lower == needle[matched] {
                    matched += 1
                    if matched == needle.count {
                        let start = index - needle.count + 1
                        if start == 0 {
                            best = (count == needle.count) ? .exact : .prefix
                        } else if best < .boundary {
                            let prev = bytes[start - 1]
                            let first = bytes[start]
                            if isASCIIWordBoundary(prev: prev, current: first) {
                                best = .boundary
                            } else if best == .noMatch {
                                best = .interior
                            }
                        }
                        matched = table[matched - 1]
                    }
                }
            }

            return best
        }
    }

    private static func isASCIIWordBoundary(prev: UInt8, current: UInt8) -> Bool {
        // camelCase boundary: lowercase letter followed by uppercase letter (e.g., myImage -> Image).
        if prev >= 97 && prev <= 122 && current >= 65 && current <= 90 {
            return true
        }
        let prevIsAlnum = (prev >= 48 && prev <= 57) || (prev >= 65 && prev <= 90) || (prev >= 97 && prev <= 122)
        return !prevIsAlnum
    }

    private static func unicodeMatchKind(needle: String, in haystack: String) -> SubstringMatch {
        let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let ns = haystack as NSString
        let totalLen = ns.length
        guard totalLen > 0 else { return .noMatch }

        var searchRange = NSRange(location: 0, length: totalLen)
        var best: SubstringMatch = .noMatch
        var attempts = 0
        let maxBoundaryScans = 8

        while searchRange.length > 0 && attempts < maxBoundaryScans {
            let found = ns.range(of: needle, options: options, range: searchRange)
            guard found.location != NSNotFound else { break }
            attempts += 1

            if found.location == 0 {
                return found.length == totalLen ? .exact : .prefix
            }
            if isUTF16WordBoundary(in: ns, at: found.location) {
                return .boundary
            }
            if best == .noMatch {
                best = .interior
            }
            let nextLocation = found.location + max(1, found.length)
            guard nextLocation < totalLen else { break }
            searchRange = NSRange(location: nextLocation, length: totalLen - nextLocation)
        }

        return best
    }

    private static func isUTF16WordBoundary(in text: NSString, at location: Int) -> Bool {
        guard location > 0 else { return true }
        let prevRange = text.rangeOfComposedCharacterSequence(at: location - 1)
        let prevStr = text.substring(with: prevRange)
        guard let prevScalar = prevStr.unicodeScalars.first else { return true }
        if !CharacterSet.alphanumerics.contains(prevScalar) {
            return true
        }
        let currRange = text.rangeOfComposedCharacterSequence(at: location)
        let currStr = text.substring(with: currRange)
        if let currScalar = currStr.unicodeScalars.first,
           CharacterSet.lowercaseLetters.contains(prevScalar),
           CharacterSet.uppercaseLetters.contains(currScalar) {
            return true
        }
        return false
    }
}
