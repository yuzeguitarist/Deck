// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@Suite("Faceted search query and matcher")
struct SearchQueryTests {
    private static let fixedCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }()

    private static let fixedNow: Date = {
        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 10
        comps.hour = 15
        comps.minute = 30
        return fixedCalendar.date(from: comps)!
    }()

    private static let todayTimestamp = Int64(fixedNow.timeIntervalSince1970)
    private static let yesterdayTimestamp = Int64(fixedNow.addingTimeInterval(-24 * 3600).timeIntervalSince1970)
    private static let lastWeekTimestamp = Int64(fixedNow.addingTimeInterval(-7 * 24 * 3600).timeIntervalSince1970)

    // MARK: - Tokenization & Parsing

    @Test("Tokenizes whitespace, full-width spaces, quotes, and deduplicates")
    func tokenizationEdgeCases() {
        let basic = SearchQuery("  image   finder\u{3000}a\tpng  ")
        #expect(basic.isMultiTerm)
        #expect(basic.usesFacetedSearch)
        #expect(basic.terms.map(\.raw) == ["image", "finder", "a", "png"])

        let dedup = SearchQuery("png PNG finder")
        #expect(dedup.terms.map(\.lowercased) == ["png", "finder"])

        let quoted = SearchQuery("\"file not found\" terminal")
        #expect(quoted.terms.count == 2)
        #expect(quoted.terms[0].raw == "file not found")
        #expect(quoted.terms[0].isQuoted)
        #expect(!quoted.terms[0].hasFacetHints)
        #expect(quoted.terms[1].raw == "terminal")
        #expect(!quoted.terms[1].isQuoted)

        let quotedType = SearchQuery("\"image\"")
        #expect(quotedType.isSingleQuotedPhrase)
        #expect(quotedType.contiguousPhrase == "image")
        #expect(!quotedType.terms[0].hasFacetHints)

        let midQuote = SearchQuery("cache.get(\"key\")")
        #expect(midQuote.terms.count == 1)
        #expect(midQuote.terms[0].raw == "cache.get(\"key\")")
        #expect(!midQuote.terms[0].isQuoted)

        let emptyQuotes = SearchQuery("\"\"")
        #expect(emptyQuotes.terms.count == 1)
        #expect(emptyQuotes.terms[0].raw == "\"\"")
        #expect(!emptyQuotes.terms[0].isQuoted)

        let longParagraph = (1...20).map { "word\($0)" }.joined(separator: " ")
        let capped = SearchQuery(longParagraph)
        #expect(capped.terms.count == 1)
        #expect(capped.isSinglePlainTerm)
    }

    @Test("Short ambiguous prefixes do not falsely trigger facet aliases")
    func noShortPrefixFacetFalsePositives() {
        for token in ["a", "i", "im", "co", "fi", "te", "u", "pn", "to"] {
            let query = SearchQuery(token, now: Self.fixedNow, calendar: Self.fixedCalendar)
            #expect(query.isSinglePlainTerm, "Token '\(token)' should remain a plain term")
            #expect(!query.terms[0].hasFacetHints)
        }
    }

    @Test("Extracts .app bundle names safely without leaking parent directories or URL schemes")
    func appBundleNameExtraction() {
        #expect(SearchQuery.appBundleName(from: "/System/Library/CoreServices/Finder.app") == "Finder")
        #expect(SearchQuery.appBundleName(from: "/Applications/Google Chrome.app/") == "Google Chrome")
        #expect(SearchQuery.appBundleName(from: "/Applications/MyTool.APP") == "MyTool")
        #expect(SearchQuery.appBundleName(from: "ios-sync://iphone") == "")
        #expect(SearchQuery.appBundleName(from: "deckclip://localhost") == "")
        #expect(SearchQuery.appBundleName(from: "/Users/me/Desktop/a.png") == "")
        #expect(SearchQuery.appBundleName(from: "") == "")
    }

    @Test("Extracts filenames from file-URL searchText while ignoring OCR lines")
    func fileNameExtraction() {
        let singleWithOCR = "/Users/me/Desktop/a1234.png\na1234.png\nInvoice 4711"
        #expect(SearchQuery.fileNames(from: singleWithOCR, pasteboardType: "public.file-url") == ["a1234.png"])

        let multi = "file:///Users/me/Desktop/Annual%20Report.pdf\n/Users/me/Desktop/chart.png\nchart.png"
        #expect(SearchQuery.fileNames(from: multi, pasteboardType: "public.file-url") == ["Annual Report.pdf", "chart.png"])

        #expect(SearchQuery.fileNames(from: "/Users/me/Desktop/a1234.png", pasteboardType: "public.utf8-plain-text").isEmpty)
    }

    @Test("Single file paths and repeated basenames use the same filename and directory")
    func singleFilePathShapes() {
        for text in ["/tmp/报告.png", "/tmp/报告.png\n报告.png", "/tmp/报告.png\r\n报告.png", "/tmp/报告.png  "] {
            let parts = SearchQuery.splitFileSearchText(text, pasteboardType: "public.file-url")
            #expect(parts.fileNames == ["报告.png"])
            #expect(parts.parentPaths == ["/tmp"])
            #expect(parts.extraText.isEmpty)
        }
        let root = SearchQuery.splitFileSearchText("/a.png", pasteboardType: "public.file-url")
        #expect(root.fileNames == ["a.png"])
        #expect(root.parentPaths.isEmpty)
        let special = SearchQuery.splitFileSearchText("/tmp/a.png\u{0B}a.png", pasteboardType: "public.file-url")
        #expect(special.fileNames == ["a.png\u{0B}a.png"])
    }

    // MARK: - Issue #248 Core Scenarios

    @Test("Issue #248: 'image finder a png' finds Finder PNG starting with a and rejects decoys")
    func issue248FinderImageSearch() {
        let target = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/a1234.png\na1234.png",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url",
            timestamp: Self.todayTimestamp
        )
        let wrongExt = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/a1234.jpg\na1234.jpg",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url",
            timestamp: Self.todayTimestamp
        )
        let wrongApp = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/a1234.png\na1234.png",
            appName: "Safari",
            appPath: "/Applications/Safari.app",
            itemType: "image",
            pasteboardType: "public.file-url",
            timestamp: Self.todayTimestamp
        )
        let wrongType = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/a1234.pdf\na1234.pdf",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "file",
            pasteboardType: "public.file-url",
            timestamp: Self.todayTimestamp
        )
        let wrongName = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/b9999.png\nb9999.png",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url",
            timestamp: Self.todayTimestamp
        )

        for variant in ["image finder a png", "a png finder image", "png a image finder", "file finder a png"] {
            let prepared = SearchQueryMatcher.PreparedQuery(SearchQuery(variant))
            #expect(SearchQueryMatcher.evaluateLiteral(prepared, against: target) != nil, "Expected hit for '\(variant)'")
            #expect(SearchQueryMatcher.evaluateLiteral(prepared, against: wrongExt) == nil)
            #expect(SearchQueryMatcher.evaluateLiteral(prepared, against: wrongApp) == nil)
            #expect(SearchQueryMatcher.evaluateLiteral(prepared, against: wrongType) == nil)
            #expect(SearchQueryMatcher.evaluateLiteral(prepared, against: wrongName) == nil)
        }
    }

    @Test("Issue #248: a short stem and format must match the same file")
    func singleCharacterFileStem() {
        let fuse = FuseSearch()
        func file(_ text: String) -> SearchCandidate {
            SearchCandidate(title: "", text: text, appName: "Finder", itemType: "image", pasteboardType: "public.file-url")
        }
        let query = SearchQueryMatcher.PreparedQuery(SearchQuery("image finder a png"))
        for (raw, text) in [
            ("image finder a png", "/tmp/image finder a png/b9999.png"),
            ("image finder a png", "/tmp/png/a1234.jpg"),
            ("image finder a png", "/tmp/a1234.jpg\n/tmp/b1234.png"),
            ("图片 访达 a png", "/tmp/b9999.png\nb9999.png\nannual report"),
            ("png finder p image", "/tmp/b9999.png"),
            ("file finder n png", "/tmp/b9999.png"),
            ("image finder 2 png", "/tmp/abc.jpg\n/tmp/xyz.png\n2026")
        ] {
            let prepared = SearchQueryMatcher.PreparedQuery(SearchQuery(raw))
            #expect(SearchQueryMatcher.evaluateLiteral(prepared, against: file(text)) == nil)
            #expect(SearchQueryMatcher.evaluateFuzzy(prepared, against: file(text), fuse: fuse) == nil)
        }
        let interior = SearchQueryMatcher.evaluateLiteral(query, against: file("/tmp/cat.png"))
        let mixed = SearchQueryMatcher.evaluateLiteral(query, against: file("/tmp/a1234.jpg\n/tmp/cat.png"))
        #expect(interior != nil && mixed == interior)
        #expect(SearchQueryMatcher.evaluateLiteral(query, against: file("file:///tmp/%41%20z.PNG")) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(query, against: file("/tmp/b9999.png\nimage finder a png"))?.tier == 3)
        let quoted = SearchQueryMatcher.PreparedQuery(SearchQuery("image finder \"a\" png"))
        #expect(SearchQueryMatcher.evaluateLiteral(quoted, against: file("/tmp/b9999.png\nannual report")) != nil)
    }

    @Test("Path pollution: 1-char token rejects parent-path-only match while >=2-char folder tokens still match")
    func filenamePrefixOutranksPathPollution() {
        let aFile = SearchCandidate(
            title: "",
            text: "/Users/example/Downloads/a1234.png\na1234.png",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url"
        )
        let boundaryFile = SearchCandidate(
            title: "",
            text: "/Users/example/Downloads/my_a_banner.png\nmy_a_banner.png",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url"
        )
        let interiorFile = SearchCandidate(
            title: "",
            text: "/Users/example/Downloads/cat.png\ncat.png",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url"
        )
        let pathOnlyFile = SearchCandidate(
            title: "",
            text: "/Users/example/Downloads/b9999.png\nb9999.png",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url"
        )
        let downloadsNameFile = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/downloads_chart.png\ndownloads_chart.png",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url"
        )

        let prepared = SearchQueryMatcher.PreparedQuery(SearchQuery("image finder a png"))
        let aScore = SearchQueryMatcher.evaluateLiteral(prepared, against: aFile)
        let boundaryScore = SearchQueryMatcher.evaluateLiteral(prepared, against: boundaryFile)
        let interiorScore = SearchQueryMatcher.evaluateLiteral(prepared, against: interiorFile)
        let pathScore = SearchQueryMatcher.evaluateLiteral(prepared, against: pathOnlyFile)

        #expect(aScore != nil && boundaryScore != nil && interiorScore != nil)
        #expect(pathScore == nil, "Unquoted 1-char token 'a' must not match solely via parent path '/Users/example/Downloads/'")
        if let aScore, let boundaryScore, let interiorScore {
            #expect(aScore > boundaryScore)
            #expect(boundaryScore > interiorScore)
        }

        // Fuzzy path must also reject parent-path-only 1-char matches.
        let fuse = FuseSearch(threshold: 0.6)
        #expect(SearchQueryMatcher.evaluateFuzzy(prepared, against: pathOnlyFile, fuse: fuse) == nil)
        #expect(SearchQueryMatcher.evaluateFuzzy(prepared, against: aFile, fuse: fuse) != nil)

        // Multi-char folder names ('downloads', 'alice') and slash tokens ('downloads/b9999.png') still match parentPaths,
        // and filename hits still outrank parent-path hits.
        let folderQuery = SearchQueryMatcher.PreparedQuery(SearchQuery("image finder downloads png"))
        let folderParentScore = SearchQueryMatcher.evaluateLiteral(folderQuery, against: pathOnlyFile)
        let folderNameScore = SearchQueryMatcher.evaluateLiteral(folderQuery, against: downloadsNameFile)
        #expect(folderParentScore != nil && folderNameScore != nil)
        if let folderNameScore, let folderParentScore {
            #expect(folderNameScore > folderParentScore)
        }

        let slashQuery = SearchQueryMatcher.PreparedQuery(SearchQuery("image finder downloads/b9999.png"))
        #expect(SearchQueryMatcher.evaluateLiteral(slashQuery, against: pathOnlyFile) != nil)

        // Unquoted 1-char ASCII alnum tokens in multi-term queries must not substring-match app names
        // (e.g. 'a' in Safari/WeChat or 'r'/'e' in Finder), while exact 1-char app names ('X') still match.
        let safariPathOnly = SearchCandidate(
            title: "",
            text: "/Users/example/Downloads/b9999.png\nb9999.png",
            appName: "Safari",
            appPath: "/Applications/Safari.app",
            itemType: "image",
            pasteboardType: "public.file-url"
        )
        let wechatRawPng = SearchCandidate(
            title: "",
            text: "",
            appName: "WeChat",
            appPath: "/Applications/WeChat.app",
            itemType: "image",
            pasteboardType: "public.png"
        )
        let xAppLink = SearchCandidate(
            title: "",
            text: "https://example.com/status/1",
            appName: "X",
            appPath: "/Applications/X.app",
            itemType: "url"
        )
        for (queryText, candidate) in [
            ("image safari a png", safariPathOnly),
            ("image finder r png", pathOnlyFile),
            ("image finder e png", pathOnlyFile),
            ("image wechat a png", wechatRawPng)
        ] {
            let q = SearchQueryMatcher.PreparedQuery(SearchQuery(queryText))
            #expect(SearchQueryMatcher.evaluateLiteral(q, against: candidate) == nil, "App substring leaked for '\(queryText)'")
            #expect(SearchQueryMatcher.evaluateFuzzy(q, against: candidate, fuse: fuse) == nil, "Fuzzy app substring leaked for '\(queryText)'")
        }
        #expect(SearchQueryMatcher.evaluateLiteral(SearchQueryMatcher.PreparedQuery(SearchQuery("link x status")), against: xAppLink) != nil)
    }

    @Test("Localized Chinese macOS Finder ('访达') matches both Chinese and English queries without path leaks")
    func localizedChineseFinder() {
        let chineseFinderImage = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/a1234.png\na1234.png",
            appName: "访达",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url"
        )

        for query in ["image finder a png", "图片 访达 a png", "图片 finder a png", "照片 访达 png"] {
            let prepared = SearchQueryMatcher.PreparedQuery(SearchQuery(query))
            #expect(SearchQueryMatcher.evaluateLiteral(prepared, against: chineseFinderImage) != nil, "Failed query: \(query)")
        }

        // Parent path segments and ".app" suffix must not match.
        for leak in ["system", "library", "coreservices", "app"] {
            let prepared = SearchQueryMatcher.PreparedQuery(SearchQuery(leak))
            #expect(SearchQueryMatcher.evaluateLiteral(prepared, against: chineseFinderImage) == nil, "Leaked appPath segment: \(leak)")
        }
    }

    @Test("Raw pasted PNG screenshot with empty searchText matches type and format facets")
    func rawScreenshotWithEmptySearchText() {
        let screenshot = SearchCandidate(
            title: "",
            text: "",
            appName: "Preview",
            appPath: "/System/Applications/Preview.app",
            itemType: "image",
            pasteboardType: "public.png"
        )

        for query in ["image preview", "png preview", ".png preview", "screenshot preview", "图片 preview"] {
            let prepared = SearchQueryMatcher.PreparedQuery(SearchQuery(query))
            #expect(SearchQueryMatcher.evaluateLiteral(prepared, against: screenshot) != nil, "Failed query: \(query)")
        }
        for miss in ["jpg preview", "file preview", "code preview"] {
            let prepared = SearchQueryMatcher.PreparedQuery(SearchQuery(miss))
            #expect(SearchQueryMatcher.evaluateLiteral(prepared, against: screenshot) == nil, "Unexpected hit: \(miss)")
        }
    }

    // MARK: - Non-Regression & Escapes

    @Test("Single-token 'text' ranks direct lexical matches strictly above facet-only .text clips")
    func singleTokenTypeStarvationProtection() {
        let directWord = SearchCandidate(title: "", text: "let text = 42", appName: "Xcode", itemType: "code")
        let interiorWord = SearchCandidate(title: "", text: "update context state", appName: "Notes", itemType: "text")
        let facetOnly = SearchCandidate(title: "", text: "Buy milk tomorrow", appName: "Notes", itemType: "text")

        let prepared = SearchQueryMatcher.PreparedQuery(SearchQuery("text"))
        let wordScore = SearchQueryMatcher.evaluateLiteral(prepared, against: directWord)
        let interiorScore = SearchQueryMatcher.evaluateLiteral(prepared, against: interiorWord)
        let facetScore = SearchQueryMatcher.evaluateLiteral(prepared, against: facetOnly)

        #expect(wordScore != nil && interiorScore != nil && facetScore != nil)
        if let wordScore, let interiorScore, let facetScore {
            #expect(wordScore.tier == 3)
            #expect(interiorScore.tier == 3)
            #expect(facetScore.tier == 2)
            #expect(wordScore > interiorScore)
            #expect(interiorScore > facetScore)
        }
    }

    @Test("Type-like words do not hijack plain text or code queries")
    func noImplicitTypeHijacking() {
        let codeSnippet = SearchCandidate(title: "", text: "final class ImageLoader {}", appName: "Xcode", itemType: "code")
        let errorLog = SearchCandidate(title: "", text: "Error: file not found in /tmp", appName: "Terminal", itemType: "text")

        let loaderQuery = SearchQueryMatcher.PreparedQuery(SearchQuery("image loader"))
        #expect(SearchQueryMatcher.evaluateLiteral(loaderQuery, against: codeSnippet) != nil)

        let errorQuery = SearchQueryMatcher.PreparedQuery(SearchQuery("file not found"))
        #expect(SearchQueryMatcher.evaluateLiteral(errorQuery, against: errorLog) != nil)
    }

    @Test("Quoted phrases enforce contiguous literal match and suppress facet expansion")
    func quotedPhraseSemantics() {
        let contiguous = SearchCandidate(title: "", text: "Error: file not found", appName: "Terminal", itemType: "text")
        let scattered = SearchCandidate(title: "", text: "found not in file", appName: "Terminal", itemType: "text")
        let screenshot = SearchCandidate(title: "", text: "", appName: "Preview", itemType: "image", pasteboardType: "public.png")

        let phrase = SearchQueryMatcher.PreparedQuery(SearchQuery("\"file not found\" terminal"))
        #expect(SearchQueryMatcher.evaluateLiteral(phrase, against: contiguous) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(phrase, against: scattered) == nil)

        let literalImage = SearchQueryMatcher.PreparedQuery(SearchQuery("\"image\""))
        #expect(SearchQueryMatcher.evaluateLiteral(literalImage, against: screenshot) == nil)
    }

    @Test("Tags, LAN flag, and relative date keywords filter naturally")
    func tagsLanAndDates() {
        let workTag = SearchQueryTag(id: 5, name: "Work")
        let todayWorkImage = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/deck.png\ndeck.png",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url",
            tagId: 5,
            receivedFromLAN: true,
            timestamp: Self.todayTimestamp
        )
        let oldUntaggedImage = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/deck.png\ndeck.png",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url",
            tagId: -1,
            receivedFromLAN: false,
            timestamp: Self.lastWeekTimestamp
        )
        let yesterdayNote = SearchCandidate(
            title: "",
            text: "Meeting notes",
            appName: "Safari",
            itemType: "text",
            tagId: SearchQuery.importantTagID,
            timestamp: Self.yesterdayTimestamp
        )

        let todayQuery = SearchQueryMatcher.PreparedQuery(
            SearchQuery("image work lan today", tags: [workTag], now: Self.fixedNow, calendar: Self.fixedCalendar)
        )
        #expect(SearchQueryMatcher.evaluateLiteral(todayQuery, against: todayWorkImage) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(todayQuery, against: oldUntaggedImage) == nil)

        let yesterdayQuery = SearchQueryMatcher.PreparedQuery(
            SearchQuery("important safari yesterday", tags: [workTag], now: Self.fixedNow, calendar: Self.fixedCalendar)
        )
        #expect(SearchQueryMatcher.evaluateLiteral(yesterdayQuery, against: yesterdayNote) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(yesterdayQuery, against: todayWorkImage) == nil)
    }

    @Test("Multi-term fuzzy fallback handles typos and omitted spaces across facets")
    func multiTermFuzzyFallback() {
        let fuse = FuseSearch(threshold: 0.6)
        let finderImage = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/a1234.png\na1234.png",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url"
        )
        let vscodeCode = SearchCandidate(
            title: "",
            text: "struct UserProfile { let id: Int }",
            appName: "Visual Studio Code",
            appPath: "/Applications/Visual Studio Code.app",
            itemType: "code"
        )

        let typoApp = SearchQueryMatcher.PreparedQuery(SearchQuery("image fnder a png"))
        #expect(SearchQueryMatcher.evaluateLiteral(typoApp, against: finderImage) == nil)
        let typoHit = SearchQueryMatcher.evaluateFuzzy(typoApp, against: finderImage, fuse: fuse)
        #expect(typoHit?.tier == 1)

        let mergedFilename = SearchQueryMatcher.PreparedQuery(SearchQuery("image finder apng"))
        let mergedHit = SearchQueryMatcher.evaluateFuzzy(mergedFilename, against: finderImage, fuse: fuse)
        #expect(mergedHit?.tier == 1)

        let vscodeHit = SearchQueryMatcher.evaluateFuzzy(
            SearchQueryMatcher.PreparedQuery(SearchQuery("vscode struct")),
            against: vscodeCode,
            fuse: fuse
        )
        #expect(vscodeHit != nil)

        // Quoted terms must never match fuzzily.
        let quotedTypo = SearchQueryMatcher.PreparedQuery(SearchQuery("image \"fnder\" a png"))
        #expect(SearchQueryMatcher.evaluateFuzzy(quotedTypo, against: finderImage, fuse: fuse) == nil)
    }

    @Test("Mixed mode checks multiple abbreviations within a single filename")
    func mixedFilenameAbbreviations() {
        let query = SearchQueryMatcher.PreparedQuery(SearchQuery("prjct pln"))
        let fuse = FuseSearch(threshold: 0.6)
        func match(_ text: String) -> SearchMatchScore? {
            let file = SearchCandidate(
                title: "", text: text, appName: "Finder", itemType: "file", pasteboardType: "public.file-url"
            )
            return SearchQueryMatcher.evaluateFuzzy(query, against: file, fuse: fuse, allowMultipleFuzzyTerms: false)
        }

        #expect(match("/Users/example/project plan.pdf")?.tier == 1)
        #expect(match("/x.png\nproject plan")?.tier == 1)
        #expect(match("/project x/plan.pdf") == nil)
        #expect(match("/project x\n/plan.pdf") == nil)
    }

    @Test("Diacritics and space-stripped app names match cleanly")
    func diacriticsAndCompactAppNames() {
        let chromeCafe = SearchCandidate(
            title: "Café Menu",
            text: "https://example.com/menu",
            appName: "Google Chrome",
            appPath: "/Applications/Google Chrome.app",
            itemType: "url"
        )
        let prepared = SearchQueryMatcher.PreparedQuery(SearchQuery("link googlechrome cafe"))
        #expect(SearchQueryMatcher.evaluateLiteral(prepared, against: chromeCafe) != nil)

        // Two-letter tokens must not match accidentally across spaces in multi-word app names ("Googl[e C]hrome").
        let shortCrossWord = SearchQueryMatcher.PreparedQuery(SearchQuery("link ec"))
        #expect(SearchQueryMatcher.evaluateLiteral(shortCrossWord, against: chromeCafe) == nil)
    }

    @Test("File-extension synonyms match Finder files without matching unrelated parent folders")
    func fileExtensionSynonyms() {
        let jpgFile = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/a1234.jpg\na1234.jpg",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url"
        )
        let jpegFile = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/a1234.jpeg\na1234.jpeg",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url"
        )
        let decoyInJpgFolder = SearchCandidate(
            title: "",
            text: "/Users/me/jpg_backup/a1234.txt\na1234.txt",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "file",
            pasteboardType: "public.file-url"
        )
        let yamlFile = SearchCandidate(
            title: "",
            text: "/Users/me/ci/deploy.yml\ndeploy.yml",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "file",
            pasteboardType: "public.file-url"
        )

        let single = SearchQueryMatcher.PreparedQuery(SearchQuery("jpeg"))
        #expect(SearchQueryMatcher.evaluateLiteral(single, against: jpgFile)?.tier == 2)
        #expect(SearchQueryMatcher.evaluateLiteral(single, against: jpegFile)?.tier == 3)
        #expect(SearchQueryMatcher.evaluateFuzzy(single, against: jpgFile, fuse: FuseSearch())?.tier == 2)

        let jpegQuery = SearchQueryMatcher.PreparedQuery(SearchQuery("image finder a jpeg"))
        #expect(SearchQueryMatcher.evaluateLiteral(jpegQuery, against: jpgFile) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(jpegQuery, against: jpegFile) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(jpegQuery, against: decoyInJpgFolder) == nil)

        let jpgQuery = SearchQueryMatcher.PreparedQuery(SearchQuery("image finder a jpg"))
        #expect(SearchQueryMatcher.evaluateLiteral(jpgQuery, against: jpegFile) != nil)

        let yamlQuery = SearchQueryMatcher.PreparedQuery(SearchQuery("file deploy yaml"))
        #expect(SearchQueryMatcher.evaluateLiteral(yamlQuery, against: yamlFile) != nil)
    }

    @Test("Multi-word custom tags and single-token relative date ranges resolve naturally")
    func multiWordTagsAndExtendedDates() {
        let uiTag = SearchQueryTag(id: 9, name: "UI Design")
        let taggedImage = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/hero.png\nhero.png",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url",
            tagId: 9,
            timestamp: Self.todayTimestamp
        )
        let untaggedImage = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/hero.png\nhero.png",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url",
            tagId: -1,
            timestamp: Self.lastWeekTimestamp
        )

        let multiWordTagQuery = SearchQuery("image ui design 本周", tags: [uiTag], now: Self.fixedNow, calendar: Self.fixedCalendar)
        #expect(multiWordTagQuery.terms.contains(where: { $0.lowercased == "ui design" && $0.facetHints.matchingTagIDs == [9] }))
        let prepared = SearchQueryMatcher.PreparedQuery(multiWordTagQuery)
        #expect(SearchQueryMatcher.evaluateLiteral(prepared, against: taggedImage) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(prepared, against: untaggedImage) == nil)

        // Quoted multi-word phrase remains strictly literal and does not trigger the tag facet.
        let quotedTagQuery = SearchQueryMatcher.PreparedQuery(
            SearchQuery("image \"UI Design\"", tags: [uiTag], now: Self.fixedNow, calendar: Self.fixedCalendar)
        )
        #expect(SearchQueryMatcher.evaluateLiteral(quotedTagQuery, against: taggedImage) == nil)

        let lastWeekQuery = SearchQueryMatcher.PreparedQuery(
            SearchQuery("image 上周", tags: [uiTag], now: Self.fixedNow, calendar: Self.fixedCalendar)
        )
        #expect(SearchQueryMatcher.evaluateLiteral(lastWeekQuery, against: untaggedImage) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(lastWeekQuery, against: taggedImage) == nil)
    }

    @Test("Fuzzy filename stem+extension patterns ('a.png', 'a*.png') match 'a1234.png' without false positives")
    func fuzzyFilenameStemExtensionPatterns() {
        let fuse = FuseSearch(threshold: 0.6)
        let target = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/a1234.png\na1234.png",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url"
        )
        let wrongStem = SearchCandidate(
            title: "",
            text: "/Users/example/Downloads/b9999.png\nb9999.png",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url"
        )
        let wrongExt = SearchCandidate(
            title: "",
            text: "/Users/me/Desktop/a1234.jpg\na1234.jpg",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url"
        )

        for pattern in ["image finder a.png", "image finder a*.png"] {
            let prepared = SearchQueryMatcher.PreparedQuery(SearchQuery(pattern))
            #expect(SearchQueryMatcher.evaluateFuzzy(prepared, against: target, fuse: fuse)?.tier == 1)
            #expect(SearchQueryMatcher.evaluateFuzzy(prepared, against: wrongStem, fuse: fuse) == nil)
            #expect(SearchQueryMatcher.evaluateFuzzy(prepared, against: wrongExt, fuse: fuse) == nil)
        }
    }

    @Test("UTF-8 folded containment handles ASCII, diacritics, Cyrillic, CJK, and long KMP needles")
    func utf8FoldedContainment() {
        #expect(SearchQueryMatcher.foldedContains("k", in: "K"))
        #expect(SearchQueryMatcher.foldedContains("cafe", in: "Café Menu"))
        #expect(SearchQueryMatcher.foldedContains("café", in: "Cafe Menu"))
        #expect(SearchQueryMatcher.foldedContains("uber", in: "ÜBER Driver"))
        #expect(SearchQueryMatcher.foldedContains("über", in: "ÜBER Driver"))
        #expect(SearchQueryMatcher.foldedContains("ss", in: "straße"))
        #expect(SearchQueryMatcher.foldedContains("привет", in: "ПРИВЕТ мир"))
        #expect(SearchQueryMatcher.foldedContains("访达", in: "中文访达测试"))
        #expect(SearchQueryMatcher.foldedContains("中文cafe店", in: "中文café店"))
        #expect(SearchQueryMatcher.foldedContains("中文cafe店", in: "中文cafe\u{301}店"))
        #expect(SearchQueryMatcher.foldedContains("中文café店", in: "中文cafe店"))
        #expect(SearchQueryMatcher.foldedContains("中文STRASSE店", in: "中文Straße店"))
        #expect(!SearchQueryMatcher.foldedContains("中文cafe店", in: "中文café馆"))
        #expect(!SearchQueryMatcher.foldedContains("swift", in: "中文剪贴板记录"))
        #expect(SearchQueryMatcher.foldedContains("abcdefghijklmnopqrst", in: "prefix ABCDEFGHIJKLMNOPQRST suffix"))
        #expect(!SearchQueryMatcher.foldedContains("abcdefghijklmnopqrst", in: "prefix abcdefghijklmnopqrsX suffix"))
    }

    @Test("File-URL folded text containment ignores parent directories while preserving filenames and OCR lines")
    func utf8FoldedFileTextContainment() {
        #expect(!SearchQueryMatcher.foldedFileTextContains("a", in: "/Users/example/Downloads/b9999.png\nb9999.png"))
        #expect(SearchQueryMatcher.foldedFileTextContains("a", in: "/Users/example/Downloads/a1234.png\na1234.png"))
        #expect(SearchQueryMatcher.foldedFileTextContains("a", in: "/Users/example/Downloads/cat.png\ncat.png"))
        #expect(SearchQueryMatcher.foldedFileTextContains("a", in: "/Users/example/Downloads/b9999.png\nb9999.png\nOCR alpha text"))
        #expect(!SearchQueryMatcher.foldedFileTextContains("a", in: "file:///Users/example/Downloads/b9999.png"))
        #expect(!SearchQueryMatcher.foldedFileTextContains("2", in: "file:///Users/example/Downloads/my%20file.png"))
        #expect(SearchQueryMatcher.foldedFileTextContains("a", in: "file:///Users/example/Downloads/a%20file.png"))
        #expect(SearchQueryMatcher.foldedFileTextContains("a", in: "~/Downloads/a1234.png"))
        #expect(!SearchQueryMatcher.foldedFileTextContains("a", in: "~/Downloads/b9999.png"))
    }

    @Test("Bidirectional bilingual and shorthand app aliases match cleanly without false positives")
    func bidirectionalAppAliases() {
        let englishFinder = SearchCandidate(
            title: "",
            text: "/Users/example/Downloads/a1234.png\na1234.png",
            appName: "Finder",
            appPath: "/System/Library/CoreServices/Finder.app",
            itemType: "image",
            pasteboardType: "public.file-url"
        )
        let englishWeChat = SearchCandidate(
            title: "",
            text: "2026年差旅电子发票",
            appName: "WeChat",
            appPath: "/Applications/WeChat.app",
            itemType: "text"
        )
        let chineseWeChat = SearchCandidate(
            title: "",
            text: "",
            appName: "微信",
            appPath: "/Applications/WeChat.app",
            itemType: "image",
            pasteboardType: "public.png"
        )
        let vsCode = SearchCandidate(
            title: "",
            text: "struct UserProfile { let id: Int }",
            appName: "Code",
            appPath: "/Applications/Visual Studio Code.app",
            itemType: "code"
        )
        let xcode = SearchCandidate(
            title: "",
            text: "struct UserProfile { let id: Int }",
            appName: "Xcode",
            appPath: "/Applications/Xcode.app",
            itemType: "code"
        )
        let englishChrome = SearchCandidate(
            title: "",
            text: "https://example.com",
            appName: "Google Chrome",
            appPath: "/Applications/Google Chrome.app",
            itemType: "url"
        )
        let englishFeishu = SearchCandidate(
            title: "",
            text: "Q4 OKR review",
            appName: "Lark",
            appPath: "/Applications/Lark.app",
            itemType: "text"
        )
        let englishWeCom = SearchCandidate(
            title: "",
            text: "报销审批通过",
            appName: "WeCom",
            appPath: "/Applications/WeCom.app",
            itemType: "text"
        )
        let englishDingTalk = SearchCandidate(
            title: "",
            text: "周会纪要",
            appName: "DingTalk",
            appPath: "/Applications/DingTalk.app",
            itemType: "text"
        )

        #expect(SearchQueryMatcher.evaluateLiteral(SearchQueryMatcher.PreparedQuery(SearchQuery("图片 访达 a png")), against: englishFinder) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(SearchQueryMatcher.PreparedQuery(SearchQuery("微信 发票")), against: englishWeChat) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(SearchQueryMatcher.PreparedQuery(SearchQuery("wx 发票")), against: englishWeChat) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(SearchQueryMatcher.PreparedQuery(SearchQuery("wechat 图片")), against: chineseWeChat) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(SearchQueryMatcher.PreparedQuery(SearchQuery("wx png")), against: chineseWeChat) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(SearchQueryMatcher.PreparedQuery(SearchQuery("vscode struct")), against: vsCode) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(SearchQueryMatcher.PreparedQuery(SearchQuery("vscode struct")), against: xcode) == nil)
        #expect(SearchQueryMatcher.evaluateLiteral(SearchQueryMatcher.PreparedQuery(SearchQuery("谷歌浏览器 链接")), against: englishChrome) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(SearchQueryMatcher.PreparedQuery(SearchQuery("飞书 okr")), against: englishFeishu) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(SearchQueryMatcher.PreparedQuery(SearchQuery("企业微信 报销")), against: englishWeCom) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(SearchQueryMatcher.PreparedQuery(SearchQuery("钉钉 周会")), against: englishDingTalk) != nil)

        let compactChrome = SearchQueryMatcher.PreparedQuery(SearchQuery("googlechrome"))
        let myApp = SearchCandidate(title: "", text: "", appName: "My App")
        let myAppQuery = SearchQueryMatcher.PreparedQuery(SearchQuery("myapp"))
        #expect(SearchQueryMatcher.evaluateLiteral(compactChrome, against: englishChrome)?.tier == 2)
        #expect(SearchQueryMatcher.evaluateFuzzy(compactChrome, against: englishChrome, fuse: FuseSearch())?.tier == 2)
        #expect(SearchQueryMatcher.evaluateLiteral(myAppQuery, against: myApp)?.tier == 3)

        // Quoted aliases stay strictly literal and do not expand.
        #expect(SearchQueryMatcher.evaluateLiteral(SearchQueryMatcher.PreparedQuery(SearchQuery("\"访达\"")), against: englishFinder) == nil)
        #expect(SearchQueryMatcher.evaluateLiteral(SearchQueryMatcher.PreparedQuery(SearchQuery("\"vscode\"")), against: vsCode) == nil)

        // Symmetric query-group comparison for exclusion conflict detection (-app:wechat vs wx).
        #expect(SearchAppAliases.sharesGroup("wechat", "wx"))
        #expect(SearchAppAliases.sharesGroup("finder", "访达"))
        let spaced = SearchQueryMatcher.PreparedQuery(SearchQuery("vs code struct"))
        #expect(SearchQueryMatcher.evaluateLiteral(spaced, against: vsCode) != nil)
        #expect(SearchQueryMatcher.evaluateLiteral(spaced, against: xcode) == nil)
        let separated = SearchCandidate(title: "", text: "system display settings", appName: "Notes")
        let settings = SearchQueryMatcher.PreparedQuery(SearchQuery("system settings"))
        #expect(SearchQueryMatcher.evaluateLiteral(settings, against: separated)?.tier == 2)
        // A standalone type word cannot replace a different word's role in an app alias.
        let withType = SearchQueryMatcher.PreparedQuery(SearchQuery("code vs code"))
        let unrelated = SearchCandidate(title: "", text: "left vs right", appName: "Notes", itemType: "code")
        #expect(SearchQueryMatcher.evaluateLiteral(withType, against: unrelated) == nil)
        #expect(SearchQuery("system  settings").contiguousPhrase == "system settings")
        let long = SearchQuery("visual studio code one two three four five six seven eight nine ten")
        #expect(long.isMultiTerm && long.terms.count <= SearchQuery.maxFacetedTerms)
        #expect(SearchAppAliases.sharesGroup("vscode", "visual studio code"))
        #expect(!SearchAppAliases.sharesGroup("vscode", "xcode"))
    }

    @Test("Ergonomic unspaced CJK compound queries split conservatively while preserving Tier-3 phrase priority")
    func unspacedCJKCompoundQueries() {
        #expect(SearchQuery("微信图片").terms.map(\.raw) == ["微信", "图片"])
        #expect(SearchQuery("访达截图").terms.map(\.raw) == ["访达", "截图"])
        #expect(SearchQuery("微信发票").terms.map(\.raw) == ["微信", "发票"])
        #expect(SearchQuery("企业微信报销").terms.map(\.raw) == ["企业微信", "报销"])
        #expect(SearchQuery("企业微信图片").terms.map(\.raw) == ["企业微信", "图片"])
        #expect(SearchQuery("图片访达").terms.map(\.raw) == ["图片", "访达"])
        #expect(SearchQuery("发票图片").terms.map(\.raw) == ["发票", "图片"])
        #expect(SearchQuery("报销截图").terms.map(\.raw) == ["报销", "截图"])
        #expect(SearchQuery("图片sunset").terms.map(\.raw) == ["图片", "sunset"])
        #expect(SearchQuery("sunset图片").terms.map(\.raw) == ["sunset", "图片"])
        #expect(SearchQuery("代码swift").terms.map(\.raw) == ["代码", "swift"])
        #expect(SearchQuery("微信png").terms.map(\.raw) == ["微信", "png"])
        #expect(SearchQuery("今天微信图片").terms.map(\.raw) == ["今天", "微信", "图片"])
        #expect(SearchQuery("今天图片").terms.map(\.raw) == ["今天", "图片"])
        #expect(SearchQuery("昨天访达").terms.map(\.raw) == ["昨天", "访达"])
        let longStem = String(repeating: "a", count: 24)
        #expect(SearchQuery("图片" + longStem).terms.map(\.raw) == ["图片", longStem])
        let paragraph = "微信" + String(repeating: "汉", count: 2048)
        #expect(SearchQuery(paragraph).terms.map(\.raw) == [paragraph])

        // Conservative non-splitting guards: short suffixes, whole aliases, ambiguous everyday-noun
        // apps (信息/预览/天气/音乐/地图), contradictory dual-type compounds, prefix-type prose phrases,
        // natural sentences, and quotes must all stay intact.
        for intact in [
            "微信号", "文件夹", "企业微信", "恢复误删照片", "微信的通知",
            "图片信息", "文件信息", "链接信息", "代码信息", "重要信息",
            "图片预览", "文件预览", "代码预览", "网页预览",
            "天气图片", "地图图片", "音乐图片", "今天天气",
            "颜色代码", "图片链接", "网页截图", "代码截图", "文本文件", "代码文件",
            "代码规范", "代码审查", "文件系统", "配置文件", "图片压缩", "颜色搭配", "网页设计"
        ] {
            #expect(SearchQuery(intact).terms.map(\.raw) == [intact], "Should not split '\(intact)'")
        }
        #expect(SearchQuery("\"微信图片\"").terms.map(\.raw) == ["微信图片"])
        #expect(SearchQuery("\"微信图片\"").isSingleQuotedPhrase)

        // Tier-3 contiguous literal phrase strictly outranks Tier-2 split faceted match.
        let literalNote = SearchCandidate(title: "", text: "请保存这份微信发票原件", appName: "Notes", itemType: "text")
        let weChatInvoice = SearchCandidate(title: "", text: "2026年差旅电子发票", appName: "WeChat", appPath: "/Applications/WeChat.app", itemType: "text")
        let prepared = SearchQueryMatcher.PreparedQuery(SearchQuery("微信发票"))
        let literalScore = SearchQueryMatcher.evaluateLiteral(prepared, against: literalNote)
        let facetedScore = SearchQueryMatcher.evaluateLiteral(prepared, against: weChatInvoice)
        #expect(literalScore != nil && facetedScore != nil)
        if let literalScore, let facetedScore {
            #expect(literalScore.tier == 3)
            #expect(facetedScore.tier == 2)
            #expect(literalScore > facetedScore)
        }
    }
}
