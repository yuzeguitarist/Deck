// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import Foundation
import NaturalLanguage
@preconcurrency import SQLite

extension MemOptBenchmark {
    @MainActor
    static func checkFacetedSearch(manager: DeckSQLManager, dbPath: String) async throws {
        let baseTs = Int64(Date().timeIntervalSince1970)
        struct FacetedFixture {
            let id: String
            let pasteboardType: PasteboardType
            let itemType: ClipItemType
            let text: String
            let appName: String
            let appPath: String
            let title: String?
            let timestamp: Int64
            let receivedFromLAN: Bool
        }

        var rows: [FacetedFixture] = [
            .init(id: "f-wrong-path", pasteboardType: .fileURL, itemType: .image,
                  text: "/tmp/png_backup/a019.webp\na019.webp", appName: "Finder", appPath: "/System/Library/CoreServices/Finder.app",
                  title: nil, timestamp: baseTs - 454, receivedFromLAN: false),
            .init(id: "f-wrong-ocr", pasteboardType: .fileURL, itemType: .image,
                  text: "/tmp/b110.png\nb110.png\nannual report", appName: "Finder", appPath: "/System/Library/CoreServices/Finder.app",
                  title: nil, timestamp: baseTs - 453, receivedFromLAN: false),
            .init(id: "f-direct-jpeg", pasteboardType: .string, itemType: .text,
                  text: "jpeg encoder", appName: "Compiler", appPath: "/Applications/Compiler.app",
                  title: nil, timestamp: baseTs - 9000, receivedFromLAN: false),
            // Issue #248 exact target: Finder image file a1234.png (prefix) > my_a_banner.png (boundary) > cat.png (interior)
            .init(id: "f-target-apng", pasteboardType: .fileURL, itemType: .image,
                  text: "/Users/example/Downloads/a1234.png\na1234.png",
                  appName: "Finder", appPath: "/System/Library/CoreServices/Finder.app",
                  title: nil, timestamp: baseTs - 500, receivedFromLAN: false),
            .init(id: "f-boundary-apng", pasteboardType: .fileURL, itemType: .image,
                  text: "/Users/example/Downloads/my_a_banner.png\nmy_a_banner.png",
                  appName: "Finder", appPath: "/System/Library/CoreServices/Finder.app",
                  title: nil, timestamp: baseTs - 460, receivedFromLAN: false),
            .init(id: "f-interior-apng", pasteboardType: .fileURL, itemType: .image,
                  text: "/Users/example/Downloads/dragon_01.png\ndragon_01.png",
                  appName: "Finder", appPath: "/System/Library/CoreServices/Finder.app",
                  title: nil, timestamp: baseTs - 455, receivedFromLAN: false),
            // Newer path-polluted Finder PNG where 'a' ONLY appears in /Users/example/Downloads/ (must be REJECTED for 'a')
            .init(id: "f-path-bpng", pasteboardType: .fileURL, itemType: .image,
                  text: "/Users/example/Downloads/b9999.png\nb9999.png",
                  appName: "Finder", appPath: "/System/Library/CoreServices/Finder.app",
                  title: nil, timestamp: baseTs - 400, receivedFromLAN: false),
            // Chinese macOS localized Finder ("访达") with English bundle path
            .init(id: "f-zh-finder-apng", pasteboardType: .fileURL, itemType: .image,
                  text: "/Users/me/Desktop/a8888.png\na8888.png",
                  appName: "访达", appPath: "/System/Library/CoreServices/Finder.app",
                  title: nil, timestamp: baseTs - 450, receivedFromLAN: false),
            // Decoys that must be excluded by "image finder a png"
            .init(id: "f-finder-ajpg", pasteboardType: .fileURL, itemType: .image,
                  text: "/Users/me/Desktop/a1234.jpg\na1234.jpg",
                  appName: "Finder", appPath: "/System/Library/CoreServices/Finder.app",
                  title: nil, timestamp: baseTs - 350, receivedFromLAN: false),
            .init(id: "f-safari-apng", pasteboardType: .fileURL, itemType: .image,
                  text: "/Users/me/Desktop/a1234.png\na1234.png",
                  appName: "Safari", appPath: "/Applications/Safari.app",
                  title: nil, timestamp: baseTs - 340, receivedFromLAN: false),
            .init(id: "f-safari-bpng", pasteboardType: .fileURL, itemType: .image,
                  text: "/Users/example/Downloads/b9999.png\nb9999.png",
                  appName: "Safari", appPath: "/Applications/Safari.app",
                  title: nil, timestamp: baseTs - 339, receivedFromLAN: false),
            .init(id: "f-finder-apdf", pasteboardType: .fileURL, itemType: .file,
                  text: "/Users/me/Desktop/a1234.pdf\na1234.pdf",
                  appName: "Finder", appPath: "/System/Library/CoreServices/Finder.app",
                  title: nil, timestamp: baseTs - 330, receivedFromLAN: false),
            // Raw pasted PNG screenshot with empty searchText
            .init(id: "f-preview-raw-png", pasteboardType: .png, itemType: .image,
                  text: "", appName: "Preview", appPath: "/System/Applications/Preview.app",
                  title: nil, timestamp: baseTs - 320, receivedFromLAN: false),
            // English macOS WeChat + VS Code fixtures for bidirectional aliases & unspaced CJK compounds
            .init(id: "f-wechat-raw-img", pasteboardType: .png, itemType: .image,
                  text: "", appName: "WeChat", appPath: "/Applications/WeChat.app",
                  title: nil, timestamp: baseTs - 318, receivedFromLAN: false),
            .init(id: "f-wechat-invoice", pasteboardType: .string, itemType: .text,
                  text: "2026年差旅电子发票和报销单据", appName: "WeChat", appPath: "/Applications/WeChat.app",
                  title: nil, timestamp: baseTs - 317, receivedFromLAN: false),
            .init(id: "f-notes-wechat-invoice-literal", pasteboardType: .string, itemType: .text,
                  text: "请归档微信发票原件", appName: "Notes", appPath: "/System/Applications/Notes.app",
                  title: nil, timestamp: baseTs - 316, receivedFromLAN: false),
            .init(id: "f-vscode-struct", pasteboardType: .string, itemType: .code,
                  text: "struct DeckAliasCheck { let ok: Bool }", appName: "Code", appPath: "/Applications/Visual Studio Code.app",
                  title: nil, timestamp: baseTs - 315, receivedFromLAN: false),
            .init(id: "f-xcode-struct-decoy", pasteboardType: .string, itemType: .code,
                  text: "struct DeckAliasCheck { let ok: Bool }", appName: "Xcode", appPath: "/Applications/Xcode.app",
                  title: nil, timestamp: baseTs - 314, receivedFromLAN: false),
            // Older code item literally containing "text" (must outrank 60 newer plain text items!)
            .init(id: "f-literal-text-code", pasteboardType: .string, itemType: .code,
                  text: "let text = \"hello\"", appName: "Xcode", appPath: "/Applications/Xcode.app",
                  title: nil, timestamp: baseTs - 600, receivedFromLAN: false),
            // Quoted phrase test items
            .init(id: "f-term-contiguous", pasteboardType: .string, itemType: .text,
                  text: "Error: file not found in /tmp", appName: "Terminal", appPath: "/System/Applications/Utilities/Terminal.app",
                  title: nil, timestamp: baseTs - 310, receivedFromLAN: false),
            .init(id: "f-term-scattered", pasteboardType: .string, itemType: .text,
                  text: "found not in file /tmp", appName: "Terminal", appPath: "/System/Applications/Utilities/Terminal.app",
                  title: nil, timestamp: baseTs - 300, receivedFromLAN: false),
            // Trailing-slash .app path + diacritic title + space-stripped app name test
            .init(id: "f-chrome-cafe", pasteboardType: .string, itemType: .url,
                  text: "https://example.com/menu", appName: "Google Chrome", appPath: "/Applications/Google Chrome.app/",
                  title: "Café Menu", timestamp: baseTs - 290, receivedFromLAN: false),
            .init(id: "f-cafe-decoy", pasteboardType: .string, itemType: .text,
                  text: "cafe \"fooXbar\" Strasbourg", appName: "Things 3", appPath: "/Applications/Things 3.app",
                  title: nil, timestamp: baseTs - 289, receivedFromLAN: false),
            .init(id: "f-project", pasteboardType: .fileURL, itemType: .file,
                  text: "/Users/me/Project 7/out.txt", appName: "MyApp", appPath: "/Applications/Packaging.app",
                  title: nil, timestamp: baseTs - 288, receivedFromLAN: false),
            .init(id: "f-app-name", pasteboardType: .string, itemType: .text,
                  text: "payload", appName: "CaféApp", appPath: "/Applications/Packaging.app",
                  title: nil, timestamp: baseTs - 287, receivedFromLAN: false),
            .init(id: "f-wx-code", pasteboardType: .string, itemType: .code,
                  text: "wx.request()", appName: "Xcode", appPath: "/Applications/Xcode.app",
                  title: nil, timestamp: baseTs - 800, receivedFromLAN: false),
            // Cyrillic & German uppercase non-ASCII case folding test
            .init(id: "f-unicode-case", pasteboardType: .string, itemType: .text,
                  text: "ПРИВЕТ мир ÜBER driver Straße Fußball", appName: "Notes", appPath: "/System/Applications/Notes.app",
                  title: nil, timestamp: baseTs - 285, receivedFromLAN: false),
            // Contiguous multi-word appName ("Image Finder") to verify no hybrid scoring inversion
            .init(id: "f-app-image-finder", pasteboardType: .string, itemType: .text,
                  text: "release checklist", appName: "Image Finder", appPath: "/Applications/Image Finder.app",
                  title: nil, timestamp: baseTs - 280, receivedFromLAN: false),
            .init(id: "f-swift-target", pasteboardType: .string, itemType: .code,
                  text: "import Foundation\nstruct NetworkFetcher { func fetch() async -> String { return \"ok\" } }",
                  appName: "Xcode", appPath: "/Applications/Xcode.app",
                  title: nil, timestamp: baseTs - 700, receivedFromLAN: false),
        ]

        // Add 60 newer Notes text items containing "a" (and "keyfinder" on 15 of them to ensure FTS5
        // single-term hits never hide localized "访达" / Finder.app rows in mixed/fuzzy/semantic modes!)
        for i in 0..<60 {
            let text = i < 15
                ? "alpha keyfinder daily note entry \(i)"
                : "alpha daily note entry \(i)"
            rows.append(.init(
                id: "f-noise-\(i)",
                pasteboardType: .string,
                itemType: .text,
                text: text,
                appName: "Notes",
                appPath: "/System/Applications/Notes.app",
                title: nil,
                timestamp: baseTs - Int64(60 - i),
                receivedFromLAN: false
            ))
        }
        let initialCount = rows.count + 60 // Insert the rest after the embedding checks.
        for i in 0..<1_001 {
            rows.append(.init(
                id: "f-py-noise-\(i)",
                pasteboardType: .string,
                itemType: .code,
                text: "import sys\ndef fetch_item_\(i)():\n    # NetworkFetcher helper\n    return \(i)\n",
                appName: "Xcode",
                appPath: "/Applications/Xcode.app",
                title: nil,
                timestamp: baseTs - Int64(130 - i % 60),
                receivedFromLAN: false
            ))
        }
        func insert(_ rows: ArraySlice<FacetedFixture>) async throws {
            for row in rows {
                let payload = Data((row.text.isEmpty ? "pngbytes" : row.text).utf8)
                let item = ClipboardItem(
                    pasteboardType: row.pasteboardType,
                    data: payload,
                    previewData: nil,
                    timestamp: row.timestamp,
                    appPath: row.appPath,
                    appName: row.appName,
                    customTitle: row.title,
                    searchText: row.text,
                    contentLength: payload.count,
                    tagId: row.id == "f-finder-apdf" ? 77 : -1,
                    receivedFromLAN: row.receivedFromLAN,
                    uniqueId: row.id,
                    itemType: row.itemType
                )
                guard await manager.insert(item: item, scheduleSemanticEmbedding: false) > 0 else {
                    throw BenchError("could not insert faceted search row \(row.id)")
                }
            }
        }
        try await insert(rows.prefix(initialCount))
        let store = DeckDataStore.shared
        func runQuery(
            _ raw: String,
            mode: SearchMode,
            typeFilter: [String]? = nil,
            limit: Int = 20
        ) async -> [String] {
            let parsed = SearchRuleParser.parseUserQuery(raw)
            let result = await store.searchItemsForAI(
                keyword: parsed.keyword,
                typeFilter: typeFilter,
                tagId: -1,
                ruleFilters: parsed.ruleFilters,
                preferredMode: mode,
                useAutoMode: false,
                limit: limit
            )
            return result?.items.map(\.uniqueId) ?? []
        }

        try await checkAmbiguousSearchTerms(manager: manager)
        guard await runQuery("vs code struct", mode: .exact).contains("f-vscode-struct") else {
            throw BenchError("multiword app alias did not match the source application")
        }
        try await checkTypedSearchRules(store: store)
        // Extending a prefix can introduce a match through German sharp S,
        // whether the previous search found a decoy or nothing at all.
        for (prefix, full, expected) in [("stras", "strasse", ["f-cafe-decoy"]), ("fus", "fussball", [])] {
            let initial = await runQuery(prefix, mode: .exact)
            let extended = await runQuery(full, mode: .exact)
            guard initial == expected, extended == ["f-unicode-case"] else {
                throw BenchError("folded prefix \(prefix) to \(full) returned \(initial) then \(extended)")
            }
        }
        let dates = SearchRuleParser.parseUserQuery("date:today+yesterday invoice type:image")
        guard dates.keyword == "invoice", dates.ruleFilters.dateIntervals.count == 2,
              dates.ruleFilters.includeTypes == [.image] else {
            throw BenchError("a multi-date rule consumed the following keyword or type")
        }
        let regexFirst = SearchRuleParser.parseUserQuery("/app: foo bar/ type:text")
        let escapedSlash = SearchRuleParser.parseUserQuery(#"/foo\/ type:image bar/ app:Finder"#)
        let slashRule = SearchRuleParser.parseUserQuery("/app:Finder /foo/")
        guard regexFirst.keyword == "/app: foo bar/", regexFirst.ruleFilters == SearchRuleFilters(includeTypes: [.text]),
              escapedSlash.keyword == #"/foo\/ type:image bar/"#, escapedSlash.ruleFilters == SearchRuleFilters(appNames: ["Finder"]),
              slashRule.keyword == "/foo/", slashRule.ruleFilters == SearchRuleFilters(appNames: ["Finder"]) else {
            throw BenchError("typed rules and explicit regexes were not separated correctly")
        }
        for (raw, expected) in [
            ("things 3", "f-cafe-decoy"), ("Project 7", "f-project"),
            ("payload PAYLOAD", "f-app-name"),
            ("myapp", "f-project"), ("app:\"My App\"", "f-project"),
            ("app:CafeApp", "f-app-name"), ("app:CafeApp payload", "f-app-name")
        ] {
            let hits = await runQuery(raw, mode: .exact)
            guard hits == [expected] else { throw BenchError("exact '\(raw)' returned \(hits)") }
        }
        guard await runQuery("-app:CafeApp payload", mode: .exact).allSatisfy({ $0 != "f-app-name" }),
              await store.fetchByApp(appName: "+", limit: 3).isEmpty,
              await store.fetchByApp(appName: "Finder", limit: 0).isEmpty,
              await store.searchItems(keyword: "image", limit: 0).isEmpty else {
            throw BenchError("app or Shortcuts filter returned out-of-scope rows")
        }
        guard await runQuery("\"foo.bar\"", mode: .mixed).isEmpty,
              await runQuery("\"recover missing pictures\"", mode: .semantic) == ["en-literal"] else {
            throw BenchError("an implicit regex or vector neighbor bypassed a quoted phrase")
        }

        // 1. Issue #248 across exact, mixed, fuzzy, and semantic (hybrid) modes:
        //    - Rejects /Users/example/Downloads/b9999.png (parent-path-only 'a') in ALL modes
        //    - Ranks prefix (a1234.png / a8888.png) > boundary (my_a_banner.png) > interior (cat.png)
        //    - Pure-facet semantic query injects ZERO unrelated vec0 prose neighbors!
        for mode in [SearchMode.exact, .mixed, .fuzzy, .semantic] {
            let ids = await runQuery("image finder a png", mode: mode)
            guard let targetIdx = ids.firstIndex(of: "f-target-apng"),
                  let zhIdx = ids.firstIndex(of: "f-zh-finder-apng"),
                  let boundaryIdx = ids.firstIndex(of: "f-boundary-apng"),
                  let interiorIdx = ids.firstIndex(of: "f-interior-apng"),
                  targetIdx < boundaryIdx, zhIdx < boundaryIdx, boundaryIdx < interiorIdx else {
                throw BenchError("faceted \(mode.rawValue) 'image finder a png' ranking wrong: \(ids)")
            }
            guard !ids.contains("f-wrong-path"), !ids.contains("f-wrong-ocr"),
                  !ids.contains("f-path-bpng"),
                  !ids.contains("f-finder-ajpg"),
                  !ids.contains("f-safari-apng"),
                  !ids.contains("f-finder-apdf"),
                  !ids.contains("en-literal"),
                  !ids.contains("en-paraphrase") else {
                throw BenchError("faceted \(mode.rawValue) 'image finder a png' leaked parent-path/decoy/prose rows: \(ids)")
            }
        }

        // Parent-path matching still works for >= 2-char folder names like "downloads".
        let downloadsHits = await runQuery("image finder downloads png", mode: .exact)
        guard downloadsHits.contains("f-path-bpng"), downloadsHits.contains("f-target-apng") else {
            throw BenchError("multi-char folder query 'image finder downloads png' missed Downloads files: \(downloadsHits)")
        }
        // 1-char tokens must not falsely match via app name substrings ('a' in Safari/WeChat, 'r'/'e' in Finder).
        for mode in [SearchMode.exact, .mixed, .fuzzy, .semantic] {
            let safariA = await runQuery("image safari a png", mode: mode)
            guard safariA.contains("f-safari-apng"), !safariA.contains("f-safari-bpng") else {
                throw BenchError("\(mode.rawValue) 'image safari a png' leaked Safari b9999.png via appName 'a': \(safariA)")
            }
            let finderR = await runQuery("image finder r png", mode: mode)
            guard finderR.contains("f-interior-apng"), !finderR.contains("f-path-bpng") else {
                throw BenchError("\(mode.rawValue) 'image finder r png' leaked Finder b9999.png via appName 'r': \(finderR)")
            }
            let wechatA = await runQuery("image wechat a png", mode: mode)
            guard !wechatA.contains("f-wechat-raw-img") else {
                throw BenchError("\(mode.rawValue) 'image wechat a png' leaked empty WeChat PNG via appName 'a': \(wechatA)")
            }
        }

        // 2. Bidirectional bilingual & shorthand aliases across exact, mixed, fuzzy, semantic, and app: rules.
        for mode in [SearchMode.exact, .mixed, .semantic] {
            let zhFinderEnglishMac = await runQuery("图片 访达 a png", mode: mode)
            guard zhFinderEnglishMac.contains("f-target-apng"),
                  zhFinderEnglishMac.contains("f-zh-finder-apng"),
                  !zhFinderEnglishMac.contains("f-path-bpng"),
                  !zhFinderEnglishMac.contains("en-literal") else {
                throw BenchError("\(mode.rawValue) bilingual '图片 访达 a png' failed: \(zhFinderEnglishMac)")
            }
            let wechatImg = await runQuery("微信 图片", mode: mode)
            guard wechatImg == ["f-wechat-raw-img"] else {
                throw BenchError("\(mode.rawValue) '微信 图片' failed: \(wechatImg)")
            }
            let wxImg = await runQuery("wx 图片", mode: mode)
            guard wxImg == ["f-wechat-raw-img"] else {
                throw BenchError("\(mode.rawValue) 'wx 图片' failed: \(wxImg)")
            }
            let vscodeHits = await runQuery("vscode DeckAliasCheck", mode: mode)
            guard vscodeHits == ["f-vscode-struct"] else {
                throw BenchError("\(mode.rawValue) 'vscode DeckAliasCheck' failed or leaked Xcode: \(vscodeHits)")
            }
        }
        // Single-term hidden-app lookup via bilingual/shorthand aliases.
        for mode in [SearchMode.exact, .mixed, .fuzzy, .semantic] {
            let singleZhFinder = await runQuery("访达", mode: mode, limit: 20)
            guard singleZhFinder.contains("f-target-apng"), singleZhFinder.contains("f-zh-finder-apng") else {
                throw BenchError("\(mode.rawValue) single-term '访达' missed English Finder: \(singleZhFinder)")
            }
            let singleVscode = await runQuery("vscode", mode: mode, limit: 20)
            guard singleVscode == ["f-vscode-struct"] else {
                throw BenchError("\(mode.rawValue) single-term 'vscode' failed: \(singleVscode)")
            }
        }
        // Explicit `app:` / `-app:` rules with bilingual & shorthand aliases.
        let ruleZhFinder = await runQuery("app:访达 type:image a", mode: .exact)
        guard ruleZhFinder.contains("f-target-apng"), !ruleZhFinder.contains("f-safari-apng") else {
            throw BenchError("explicit app:访达 failed: \(ruleZhFinder)")
        }
        let ruleVscode = await runQuery("app:vscode DeckAliasCheck", mode: .exact)
        guard ruleVscode == ["f-vscode-struct"] else {
            throw BenchError("explicit app:vscode failed or leaked Xcode: \(ruleVscode)")
        }
        let ruleExcludeVscode = await runQuery("-app:vscode DeckAliasCheck", mode: .exact)
        guard ruleExcludeVscode == ["f-xcode-struct-decoy"] else {
            throw BenchError("explicit -app:vscode did not exclude Code or wrongly excluded Xcode: \(ruleExcludeVscode)")
        }
        let ruleExcludeWechat = await runQuery("-app:微信 电子发票", mode: .exact)
        guard !ruleExcludeWechat.contains("f-wechat-invoice") else {
            throw BenchError("explicit -app:微信 did not exclude WeChat: \(ruleExcludeWechat)")
        }

        // 3. Ergonomic unspaced CJK compounds ("微信图片", "访达截图", "微信发票") with Tier-3 priority.
        for mode in [SearchMode.exact, .mixed, .semantic] {
            let unspacedWechatImg = await runQuery("微信图片", mode: mode)
            guard unspacedWechatImg == ["f-wechat-raw-img"] else {
                throw BenchError("\(mode.rawValue) unspaced '微信图片' failed: \(unspacedWechatImg)")
            }
            let unspacedFinderShot = await runQuery("访达截图", mode: mode)
            guard unspacedFinderShot.contains("f-target-apng"), unspacedFinderShot.contains("f-zh-finder-apng") else {
                throw BenchError("\(mode.rawValue) unspaced '访达截图' failed: \(unspacedFinderShot)")
            }
            let unspacedInvoice = await runQuery("微信发票", mode: mode)
            guard let literalIdx = unspacedInvoice.firstIndex(of: "f-notes-wechat-invoice-literal"),
                  let wechatIdx = unspacedInvoice.firstIndex(of: "f-wechat-invoice"),
                  literalIdx < wechatIdx else {
                throw BenchError("\(mode.rawValue) unspaced '微信发票' Tier-3 precedence failed: \(unspacedInvoice)")
            }
        }

        // 4. Bilingual order-independent + file alias on Finder image.
        let reordered = await runQuery("png a finder image", mode: .exact)
        guard reordered.prefix(2).contains("f-target-apng") else {
            throw BenchError("reordered 'png a finder image' failed: \(reordered)")
        }
        let asFile = await runQuery("file finder a png", mode: .exact)
        guard asFile.prefix(2).contains("f-target-apng") else {
            throw BenchError("'file finder a png' should also match Finder image file: \(asFile)")
        }

        // 5. Raw PNG screenshot with empty searchText.
        for mode in [SearchMode.exact, .mixed, .semantic] {
            let previewImg = await runQuery("image preview", mode: mode)
            guard previewImg == ["f-preview-raw-png"] else {
                throw BenchError("\(mode.rawValue) 'image preview' failed or leaked noise: \(previewImg)")
            }
            let previewPng = await runQuery("png preview", mode: mode)
            guard previewPng == ["f-preview-raw-png"] else {
                throw BenchError("\(mode.rawValue) 'png preview' failed or leaked noise: \(previewPng)")
            }
        }

        let prose = SearchSnapshot(
            uniqueId: "noise", rowId: 1, timestamp: 0, title: "",
            text: "Review background CPU activity and Energy Impact on the Mac after closing active windows. An indexing task wakes every thirty seconds.",
            appName: "Notes"
        )
        guard SearchService.shared.searchUniqueIds(
            query: "how to avoid merge conflicts", within: [prose], mode: .mixed
        ).isEmpty else {
            throw BenchError("independent fuzzy guesses matched unrelated prose")
        }

        let wrongExtension = SearchSnapshot(
            uniqueId: "wrong", rowId: 1, timestamp: 0, title: "", text: "/tmp/p Xpng.jpg",
            appName: "Finder", itemType: "image", pasteboardType: "public.file-url"
        )
        let dotted = SearchQuery("p .png", fileTypeSelected: true)
        guard SearchService.shared.searchUniqueIds(query: dotted, within: [wrongExtension], mode: .mixed).isEmpty,
              SearchService.shared.searchUniqueIds(query: dotted, within: [wrongExtension], mode: .regex) == ["wrong"] else {
            throw BenchError("a literal format dot and an explicit regex wildcard were confused")
        }

        // 6. Multi-term fuzzy typo tolerance in mixed mode.
        let typoApp = await runQuery("image fnder a png", mode: .mixed)
        guard typoApp.first == "f-target-apng" || typoApp.first == "f-zh-finder-apng",
              !typoApp.contains("f-path-bpng") else {
            throw BenchError("mixed typo 'image fnder a png' failed: \(typoApp)")
        }
        let mergedFile = await runQuery("image finder apng", mode: .mixed)
        guard mergedFile.first == "f-target-apng" || mergedFile.first == "f-zh-finder-apng" else {
            throw BenchError("mixed merged 'image finder apng' failed: \(mergedFile)")
        }

        // 7. Single-token "text" must rank direct literal match ahead of 60 newer plain text clips.
        let textHits = await runQuery("text", mode: .exact)
        guard textHits.first == "f-literal-text-code" else {
            throw BenchError("single-token 'text' was starved by .text items: \(textHits.prefix(5))")
        }

        // 8. Typed rules without "/" marker + SQL push-down under 60 newer Notes decoys.
        let typedRules = await runQuery("type:image app:Finder a", mode: .exact)
        guard typedRules.contains("f-target-apng"), typedRules.contains("f-zh-finder-apng"),
              !typedRules.contains("f-safari-apng"), !typedRules.contains("f-finder-apdf") else {
            throw BenchError("typed rules 'type:image app:Finder a' failed: \(typedRules)")
        }
        let multiAppRule = await runQuery("app:Finder app:Preview image", mode: .exact)
        guard multiAppRule.contains("f-preview-raw-png"), multiAppRule.contains("f-target-apng") else {
            throw BenchError("merged multiple app rules failed: \(multiAppRule)")
        }

        // 9. Quoted phrase + contiguous phrase precedence + explicit regex protection.
        let quotedPhrase = await runQuery("\"file not found\" terminal", mode: .exact)
        guard quotedPhrase == ["f-term-contiguous"] else {
            throw BenchError("quoted phrase failed: \(quotedPhrase)")
        }
        for mode in [SearchMode.exact, .semantic] {
            let phraseOrder = await runQuery("file not found", mode: mode)
            guard let contiguousIdx = phraseOrder.firstIndex(of: "f-term-contiguous"),
                  let scatteredIdx = phraseOrder.firstIndex(of: "f-term-scattered"),
                  contiguousIdx < scatteredIdx else {
                throw BenchError("\(mode.rawValue) contiguous 'file not found' did not outrank scattered hit: \(phraseOrder)")
            }
        }
        let quotedLiteralType = await runQuery("\"image\"", mode: .exact)
        guard !quotedLiteralType.contains("f-preview-raw-png") else {
            throw BenchError("quoted '\"image\"' should not match empty screenshot: \(quotedLiteralType)")
        }
        let quotedRuleText = SearchRuleParser.parseUserQuery("\"foo type:image\" app:Finder")
        guard quotedRuleText.keyword == "\"foo type:image\"",
              quotedRuleText.ruleFilters.includeTypes.isEmpty,
              quotedRuleText.ruleFilters.appNames == ["Finder"] else {
            throw BenchError("typed rule parser altered rule-like text inside quotes: \(quotedRuleText)")
        }
        let unmatchedQuoteRule = SearchRuleParser.parseUserQuery("12\" monitor app:Finder")
        guard unmatchedQuoteRule.keyword == "12\" monitor",
              unmatchedQuoteRule.ruleFilters.appNames == ["Finder"] else {
            throw BenchError("unmatched quote broke trailing typed rule: \(unmatchedQuoteRule)")
        }
        let regexParsed = SearchRuleParser.parseUserQuery("/app:.*bar/")
        guard regexParsed.keyword == "/app:.*bar/", regexParsed.ruleFilters.isEmpty else {
            throw BenchError("explicit regex '/app:.*bar/' was altered by typed rule parser")
        }
        let rulePlusRegex = SearchRuleParser.parseUserQuery("type:text /app:.*bar/")
        guard rulePlusRegex.keyword == "/app:.*bar/",
              rulePlusRegex.ruleFilters.includeTypes == [.text],
              rulePlusRegex.ruleFilters.appNames.isEmpty else {
            throw BenchError("typed rule + regex 'type:text /app:.*bar/' broke: \(rulePlusRegex)")
        }
        let regexPlusRule = SearchRuleParser.parseUserQuery("/app:.*bar/ type:text")
        guard regexPlusRule.keyword == "/app:.*bar/",
              regexPlusRule.ruleFilters.includeTypes == [.text],
              regexPlusRule.ruleFilters.appNames.isEmpty else {
            throw BenchError("regex + typed rule '/app:.*bar/ type:text' broke: \(regexPlusRule)")
        }
        let spacedRuleRegex = SearchRuleParser.parseUserQuery("type:text /app: foo bar/")
        guard spacedRuleRegex.keyword == "/app: foo bar/",
              spacedRuleRegex.ruleFilters.includeTypes == [.text],
              spacedRuleRegex.ruleFilters.appNames.isEmpty else {
            throw BenchError("typed rule + spaced regex broke: \(spacedRuleRegex)")
        }

        // 10. Single-term localized `.app` bundle ("finder" -> "访达") under >15 FTS "keyfinder" hits,
        //     plus single-term space-stripped app name ("googlechrome") with trailing slash appPath.
        for mode in [SearchMode.exact, .mixed, .fuzzy, .semantic] {
            let singleFinder = await runQuery("finder", mode: mode, limit: 40)
            guard singleFinder.contains("f-zh-finder-apng"), singleFinder.contains("f-target-apng") else {
                throw BenchError("\(mode.rawValue) single-term 'finder' missed localized '访达' under FTS hits: \(singleFinder.prefix(10))")
            }
            let singleChrome = await runQuery("googlechrome", mode: mode, limit: 20)
            guard singleChrome.contains("f-chrome-cafe") else {
                throw BenchError("\(mode.rawValue) single-term 'googlechrome' missed Google Chrome (trailing slash): \(singleChrome)")
            }
        }

        // 11. Unicode diacritics & non-ASCII case folding in unencrypted `.exact` SQLite search.
        let exactCafeFacet = await runQuery("link googlechrome cafe", mode: .exact)
        guard exactCafeFacet == ["f-chrome-cafe"] else {
            throw BenchError("exact diacritic faceted 'link googlechrome cafe' failed: \(exactCafeFacet)")
        }
        for mode in [SearchMode.exact, .mixed] {
            let hits = await runQuery("cafe", mode: mode)
            guard hits.contains("f-chrome-cafe"), hits.contains("f-cafe-decoy") else {
                throw BenchError("\(mode.rawValue) single-term diacritic 'cafe' failed: \(hits)")
            }
        }
        let exactCyrillic = await runQuery("привет", mode: .exact)
        let exactGerman = await runQuery("uber", mode: .exact)
        guard await runQuery("app:Notes uber", mode: .exact) == ["f-unicode-case"],
              await runQuery("-app:Notes uber", mode: .exact).isEmpty else {
            throw BenchError("folded single-word candidates did not respect the app filter")
        }
        guard exactCyrillic.contains("f-unicode-case"), exactGerman.contains("f-unicode-case") else {
            throw BenchError("exact Unicode case/diacritic folding failed: cyrillic=\(exactCyrillic) german=\(exactGerman)")
        }

        // 12. File-extension synonyms ("jpeg" -> ".jpg") & ergonomic "a.png" / "a*.png" in mixed mode.
        let jpegSynonym = await runQuery("image finder a jpeg", mode: .exact)
        guard jpegSynonym == ["f-finder-ajpg"] else {
            throw BenchError("extension synonym 'image finder a jpeg' failed: \(jpegSynonym)")
        }
        let dotPng = await runQuery("image finder a.png", mode: .mixed)
        let globPng = await runQuery("image finder a*.png", mode: .mixed)
        guard dotPng.contains("f-target-apng"), !dotPng.contains("f-path-bpng"), !dotPng.contains("f-finder-ajpg"),
              globPng.contains("f-target-apng"), !globPng.contains("f-path-bpng"), !globPng.contains("f-finder-ajpg") else {
            throw BenchError("mixed filename stem+ext patterns failed: dot=\(dotPng) glob=\(globPng)")
        }

        // 13. Hybrid `.semantic` scoring: contiguous appName ("Image Finder") must outrank scattered faceted hits,
        //     and pure-facet "image finder" must not leak unrelated Notes prose.
        let hybridAppOrder = await runQuery("image finder", mode: .semantic, limit: 20)
        guard let contiguousAppIdx = hybridAppOrder.firstIndex(of: "f-app-image-finder"),
              let scatteredImgIdx = hybridAppOrder.firstIndex(of: "f-target-apng"),
              contiguousAppIdx < scatteredImgIdx,
              !hybridAppOrder.contains("en-literal") else {
            throw BenchError("semantic 'image finder' ranking or noise wrong: \(hybridAppOrder.prefix(10))")
        }

        // 14. Mixed facet + semantic queries with real native embeddings:
        //     - "image finder sunset" strips facets & pre-filters vec0 (finds Finder golden-hour image, excludes Safari/Notes)
        //     - "图片 sunset" strips Chinese facet so "sunset" stays in 512D English space (no 300D hijack)
        //     - "微信 发票" / "微信发票" strips Chinese app facet -> pre-filters WeChat.app on English macOS
        //     - TopBar `Links` (`typeFilter: ["url"]`) + "image" treats "image" as content (conflict resolution)
        //     - "finder crash log" automatically falls back when no Finder crash logs exist
        try await checkHybridFacetStripping(manager: manager, dbPath: dbPath, baseTs: baseTs, runQuery: runQuery)

        // 15. Verify covering & composite SQLite indexes with EXPLAIN QUERY PLAN.
        try verifyFacetedIndexQueryPlans(dbPath: dbPath)

        // 16. In-memory rule filter (`lang:swift`) + faceted keyword headroom under 1,001 newer Python decoys via panel search.
        store.setPanelActive(true)
        try await insert(rows.dropFirst(initialCount))
        let swiftParsed = SearchRuleParser.parseUserQuery("lang:swift code xcode NetworkFetcher")
        store.search(
            keyword: swiftParsed.keyword,
            typeFilter: nil,
            tagId: -1,
            ruleFilters: swiftParsed.ruleFilters,
            searchMode: .exact
        )
        guard await wait(10, { !store.isLoading && store.searchTask == nil }) else {
            throw BenchError("timed out waiting for lang:swift faceted panel search")
        }
        guard store.items.map(\.uniqueId) == ["f-swift-target"] else {
            throw BenchError("lang:swift + faceted keyword starved under 1,001 Python decoys: \(store.items.map(\.uniqueId))")
        }

        // 17. AppIntents (`searchItems` & `fetchByApp`) inherit universal faceted search & app bundle/alias matching.
        let intentHits = await store.searchItems(keyword: "image finder a png", limit: 10).map(\.uniqueId)
        guard intentHits.prefix(2).contains("f-target-apng"),
              intentHits.prefix(2).contains("f-zh-finder-apng"),
              !intentHits.contains("f-path-bpng") else {
            throw BenchError("AppIntents searchItems missed faceted Finder images or leaked path decoy: \(intentHits)")
        }
        let intentAppHits = await store.fetchByApp(appName: "访达", limit: 10).map(\.uniqueId)
        guard intentAppHits.contains("f-zh-finder-apng"), intentAppHits.contains("f-target-apng") else {
            throw BenchError("AppIntents fetchByApp('访达') missed Finder items: \(intentAppHits)")
        }

        // A body hit must rank before newer app aliases.
        for mode in [SearchMode.exact, .mixed] {
            let hits = await runQuery("wx", mode: mode)
            guard hits.first == "f-wx-code", hits.contains("f-wechat-invoice") else {
                throw BenchError("app aliases displaced the literal wx hit: \(hits)")
            }
        }

        // 18. Multi-page faceted pagination (>120 hits) across `.exact` and `.semantic` modes.
        // Include a second full encrypted batch. A camel-case boundary in its
        // older half must outrank newer interior matches without losing case.
        for i in 0..<1000 {
            let prefix = switch i {
            case 0..<125: "pag_az"
            case 500: "zbest"
            case 800: "otherZ"
            default: "otherz"
            }
            let fileName = "\(prefix)\(String(format: "%03d", i)).png"
            let phrase = i == 500 ? "dense phrase" : "dense other phrase"
            let pathText = "/Users/me/Gallery/\(fileName)\n\(fileName)\n\(phrase)" + (i < 100 ? " fullbatch" : "")
            let item = ClipboardItem(
                pasteboardType: .fileURL,
                data: Data(pathText.utf8),
                previewData: nil,
                timestamp: baseTs - Int64(2000 + i),
                appPath: "/System/Library/CoreServices/Finder.app",
                appName: "Finder",
                customTitle: nil,
                searchText: pathText,
                contentLength: pathText.utf8.count,
                tagId: -1,
                receivedFromLAN: false,
                uniqueId: "f-page-\(i)",
                itemType: .image
            )
            guard await manager.insert(item: item, scheduleSemanticEmbedding: false) > 0 else {
                throw BenchError("could not insert pagination faceted row \(i)")
            }
        }
        // A full page of literal phrases must retain its recency order. The
        // text-only filter must still reject those file rows before any shortcut.
        let frequent = await runQuery("dense other", mode: .exact, limit: 125)
        let excluded = await runQuery("dense other", mode: .exact, typeFilter: ["text"], limit: 125)
        guard frequent == (0..<125).map({ "f-page-\($0)" }), excluded.isEmpty else {
            throw BenchError("frequent phrase changed recency or bypassed the type filter")
        }
        for mode in [SearchMode.exact, .semantic] {
            let pagedHits = await runQuery("image finder pag_a png", mode: mode, limit: 125)
            guard pagedHits.count == 125 else {
                throw BenchError("\(mode.rawValue) faceted search truncated >100 hits: got \(pagedHits.count)")
            }
        }
        store.search(keyword: "image finder pag_a png", typeFilter: nil, tagId: -1, ruleFilters: SearchRuleFilters(), searchMode: .exact)
        guard await wait(10, { !store.isLoading && store.searchTask == nil }),
              store.items.count == Const.pageSize, store.hasMoreData else {
            throw BenchError("faceted panel search page 1 failed: count=\(store.items.count) hasMore=\(store.hasMoreData)")
        }
        store.loadNextPage()
        guard await wait(10, { !store.isLoading && store.items.count >= Const.pageSize * 2 }) else {
            throw BenchError("faceted panel loadNextPage failed: count=\(store.items.count)")
        }
        guard store.hasMoreData else { throw BenchError("keyword paging stopped at the first 100 candidates") }
        store.loadNextPage()
        guard await wait(10, { !store.isLoading }), store.items.count == 125,
              Set(store.items.map(\.uniqueId)).count == 125, !store.hasMoreData else {
            throw BenchError("keyword page 3 duplicated hits or ended at \(store.items.count)")
        }
        guard await store.jumpToTrueListTail(), store.items.last?.uniqueId == "f-page-124" else {
            throw BenchError("faceted panel jumpToTrueListTail failed: last=\(store.items.last?.uniqueId ?? "nil")")
        }
        guard await store.jumpToTrueListHead(), store.items.first?.uniqueId == "f-page-0" else {
            throw BenchError("faceted panel jumpToTrueListHead failed: first=\(store.items.first?.uniqueId ?? "nil")")
        }

        store.search(keyword: "fullbatch", typeFilter: nil, tagId: -1, ruleFilters: .init(), searchMode: .exact)
        guard await wait(10, { !store.isLoading && store.searchTask == nil }), store.hasMoreData else {
            throw BenchError("expected two full pages")
        }
        store.loadNextPage()
        guard await wait(10, { !store.isLoading }), store.items.count == 100, !store.hasMoreData else {
            throw BenchError("a full last page advertised nonexistent hits")
        }

        try await checkDenseFilenameRanking(runQuery: runQuery)

        // A single letter has no query vector. Respect the requested limit on fallback.
        let single = await runQuery("z", mode: .semantic, limit: 125)
        guard single.count == 125 else {
            throw BenchError("semantic single-letter fallback stopped after \(single.count) hits")
        }

        // 19. End-to-end Security Mode `.semantic` Branch 1/2/3 verification (encrypted DB).
        try await checkEncryptedHybridFacetSearch(manager: manager, runQuery: runQuery)

        print("MEMOPT_FACETED_SEARCH_OK")
    }

    @MainActor
    private static func checkHybridFacetStripping(
        manager: DeckSQLManager,
        dbPath: String,
        baseTs: Int64,
        runQuery: (String, SearchMode, [String]?, Int) async -> [String]
    ) async throws {
        let hybridRows: [(id: String, pb: PasteboardType, type: ClipItemType, text: String, app: String, path: String, ts: Int64)] = [
            ("h-finder-golden-hour", .png, .image,
             "Golden hour dusk over the ocean horizon with orange clouds at twilight",
             "Finder", "/System/Library/CoreServices/Finder.app", baseTs - 20),
            ("h-safari-golden-hour", .png, .image,
             "Golden hour dusk over the ocean horizon with orange clouds at twilight",
             "Safari", "/Applications/Safari.app", baseTs - 19),
            ("h-notes-sunset-prose", .string, .text,
             "Watching the sunset over the beach yesterday evening",
             "Notes", "/System/Applications/Notes.app", baseTs - 18),
            ("h-url-image-api", .publicURL, .url,
             "https://docs.example.com/pictures-upload-and-photo-gallery-guide",
             "Safari", "/Applications/Safari.app", baseTs - 17),
            ("h-terminal-crash", .string, .text,
             "Fatal crash dump stack trace exception in background daemon process",
             "Terminal", "/System/Applications/Utilities/Terminal.app", baseTs - 16),
            ("h-wechat-receipt-zh", .string, .text,
             "财务报销单据和税务凭证已经发给你了",
             "WeChat", "/Applications/WeChat.app", baseTs - 15),
            ("h-notes-receipt-decoy", .string, .text,
             "财务报销单据和税务凭证整理清单",
             "Notes", "/System/Applications/Notes.app", baseTs - 14),
            ("h-yaml-code-snippet", .string, .code,
             "services:\n  api:\n    image: nginx:alpine\n    ports:\n      - \"8080:80\"\n# container deployment configuration",
             "Code", "/Applications/Visual Studio Code.app", baseTs - 13),
            ("h-color-palette-note", .string, .text,
             "Brand palette hex value for primary button styling: #FF5733 and accent teal",
             "Notes", "/System/Applications/Notes.app", baseTs - 12),
            ("h-photos", .string, .text, "Photographs", "Notes", "/Applications/Notes.app", baseTs - 35),
            ("h-recovery-image", .png, .image, "recover missing", "Preview", "/Applications/Preview.app", baseTs - 15),
            ("h-format-jpg", .fileURL, .image, "/tmp/z888.jpg\nGolden hour dusk over the ocean horizon with orange clouds at twilight", "Safari", "/Applications/Safari.app", baseTs - 31),
            ("h-slack-deploy", .string, .text,
             "Production rollout window starts tonight after smoke tests pass",
             "Slack", "/Applications/Slack.app", baseTs - 11),
        ]

        for row in hybridRows {
            let item = ClipboardItem(
                pasteboardType: row.pb,
                data: Data(row.text.utf8),
                previewData: nil,
                timestamp: row.ts,
                appPath: row.path,
                appName: row.app,
                customTitle: nil,
                searchText: row.text,
                contentLength: row.text.utf8.count,
                tagId: -1,
                receivedFromLAN: false,
                uniqueId: row.id,
                itemType: row.type
            )
            guard await manager.insert(item: item, scheduleSemanticEmbedding: true) > 0 else {
                throw BenchError("could not insert hybrid facet test row \(row.id)")
            }
        }
        manager.reinitialize()
        guard await waitForEmbeddings(dbPath: dbPath, timeout: 30) else {
            throw BenchError("hybrid facet test rows did not finish embedding")
        }

        try await checkHybridConstraints(runQuery: runQuery)

        // A. "image finder sunset": strips "image" + "finder", embeds "sunset", pre-filters vec0 to Finder images!
        let finderSunset = await runQuery("image finder sunset", .semantic, nil, 10)
        guard finderSunset.first == "h-finder-golden-hour",
              !finderSunset.contains("h-safari-golden-hour"),
              !finderSunset.contains("h-notes-sunset-prose"),
              !finderSunset.contains("f-path-bpng") else {
            throw BenchError("semantic 'image finder sunset' failed facet pre-filtering or leaked unrelated files: \(finderSunset)")
        }

        // B. "图片 sunset": strips Chinese "图片" so "sunset" embeds in 512D English space (no 300D Chinese hijack!).
        let zhImageSunset = await runQuery("图片 sunset", .semantic, nil, 10)
        guard zhImageSunset.contains("h-finder-golden-hour"),
              zhImageSunset.contains("h-safari-golden-hour"),
              !zhImageSunset.contains("h-notes-sunset-prose") else {
            throw BenchError("semantic '图片 sunset' suffered 300D/512D hijack or leaked text: \(zhImageSunset)")
        }

        // C. Explicit TopBar `Links` (`typeFilter = ["url"]`) + "image" treats "image" as content, not conflicting facet.
        let linkImage = await runQuery("image", .semantic, ["url"], 10)
        guard linkImage.contains("h-url-image-api") else {
            throw BenchError("semantic TopBar Links + 'image' treated conflicting facet instead of content: \(linkImage)")
        }

        // D. Automatic full-query fallback: "finder crash log" has 0 Finder crash logs, so it falls back
        //    to Terminal crash log AND ranks it #1 (failed Finder facet must NOT boost unrelated Finder files above it!).
        let fallbackCrash = await runQuery("finder crash log", .semantic, nil, 10)
        guard fallbackCrash.first == "h-terminal-crash" else {
            throw BenchError("semantic 'finder crash log' failed automatic full-query fallback ranking (#1 expected h-terminal-crash): \(fallbackCrash)")
        }

        // E. Conflicting inferred facets ("color code") and extension-only code queries ("yaml container deployment")
        //    must not become unsatisfiable or file-URL-only filters in semantic mode.
        let colorCode = await runQuery("color code", .semantic, nil, 10)
        guard !colorCode.isEmpty else {
            throw BenchError("semantic 'color code' returned empty due to conflicting itemType facets")
        }
        let yamlCode = await runQuery("yaml container deployment", .semantic, nil, 10)
        guard yamlCode.contains("h-yaml-code-snippet") else {
            throw BenchError("semantic 'yaml container deployment' was hijacked by file-URL extension filter: \(yamlCode)")
        }

        // F. Chinese app facet + Chinese semantic query ("微信 发票" and unspaced "微信发票") when Chinese embeddings exist.
        let hasChineseEmbedding = NLEmbedding.wordEmbedding(for: .simplifiedChinese) != nil
            || NLEmbedding.sentenceEmbedding(for: .simplifiedChinese) != nil
        if hasChineseEmbedding {
            for query in ["微信 发票", "微信发票"] {
                let wechatInvoiceSem = await runQuery(query, .semantic, nil, 10)
                guard wechatInvoiceSem.contains("h-wechat-receipt-zh"),
                      !wechatInvoiceSem.contains("h-notes-receipt-decoy") else {
                    throw BenchError("semantic '\(query)' failed WeChat pre-filtering: \(wechatInvoiceSem)")
                }
            }
        }
        print("MEMOPT_HYBRID_FACET_STRIP_OK")
    }

    @MainActor
    private static func checkHybridConstraints(
        runQuery: (String, SearchMode, [String]?, Int) async -> [String]
    ) async throws {
        for mode in [SearchMode.exact, .mixed, .fuzzy, .semantic] {
            let rule = await runQuery("type:image app:Finder p png", mode, nil, 20)
            let positive = await runQuery("type:image app:Finder a .png", mode, nil, 20)
            let tab = await runQuery("finder a png", mode, ["image"], 20)
            guard !rule.contains("f-path-bpng"), positive.contains("f-target-apng"), tab.contains("f-target-apng"),
                  !tab.contains("f-wrong-path"), !tab.contains("f-wrong-ocr") else {
                throw BenchError("filename context lost for \(mode.rawValue) rules or tab: \(rule), \(tab)")
            }
        }
        let pictures = await runQuery("pictures", .semantic, nil, 10)
        guard pictures.contains("h-photos"), pictures.contains("h-recovery-image") else {
            throw BenchError("a type hint displaced semantic matches or vice versa: \(pictures)")
        }
        let recovery = await runQuery("recover missing pictures", .semantic, nil, 5)
        guard recovery.first == "en-literal", recovery.contains("en-paraphrase") else {
            throw BenchError("an OCR match displaced the original semantic result: \(recovery)")
        }
        let quoted = await runQuery("\"file not found\" terminal", .semantic, nil, 10)
        let format = await runQuery("image safari png sunset", .semantic, nil, 10)
        let letter = await runQuery("image finder q png sunset", .semantic, nil, 10)
        guard quoted == ["f-term-contiguous"], format == ["h-safari-golden-hour"], letter.isEmpty else {
            throw BenchError("semantic search lost a phrase, format or filename condition: \(quoted), \(format), \(letter)")
        }
    }

    @MainActor
    private static func checkDenseFilenameRanking(
        runQuery: (String, SearchMode, [String]?, Int) async -> [String]
    ) async throws {
        let prefix = await runQuery("image finder z png", .exact, nil, 2)
        let literal = await runQuery("jpeg", .exact, nil, 1)
        guard prefix == ["f-page-500", "f-page-800"], literal == ["f-direct-jpeg"] else {
            throw BenchError("older filename prefix or literal displaced by newer hits: \(prefix), \(literal)")
        }
    }

    @MainActor
    private static func checkEncryptedHybridFacetSearch(
        manager: DeckSQLManager,
        runQuery: (String, SearchMode, [String]?, Int) async -> [String]
    ) async throws {
        try await withEncryptedSearchFixtures(manager) {
            try await verifyEncryptedScope(manager)
            try await verifyEncryptedRanking(runQuery: runQuery)
        }
    }

    @MainActor
    private static func verifyEncryptedRanking(
        runQuery: (String, SearchMode, [String]?, Int) async -> [String]
    ) async throws {
        try await checkHybridConstraints(runQuery: runQuery)

        try await checkDenseFilenameRanking(runQuery: runQuery)

        // A deeper contiguous hit must survive a full batch of scattered matches.
        guard await runQuery("dense phrase", .exact, nil, 1) == ["f-page-500"],
              await runQuery("payload PAYLOAD", .exact, nil, 1) == ["f-app-name"] else {
            throw BenchError("encrypted exact search lost the best phrase or a repeated term")
        }

        // The newer Xcode decoy must not consume the only slot before filtering.
        for rules in [SearchRuleFilters(appNames: ["vscode"]), SearchRuleFilters(appNamesExclude: ["Xcode"])] {
            for regex in [false, true] {
                let hits = await DeckDataStore.shared.searchKeywordResults(
                    keyword: regex ? "/DeckAliasCheck/" : "DeckAliasCheck",
                    searchPattern: "DeckAliasCheck", isExplicitRegex: regex,
                    typeFilter: nil, tagId: -1, ruleFilters: rules, mode: .exact, candidateLimit: 1
                )
                guard hits?.items.first?.uniqueId == "f-vscode-struct" else {
                    throw BenchError("encrypted app filter applied after truncation, regex=\(regex)")
                }
            }
        }

        // Branch 1 (pure facet/short filename in Security Mode): rejects b9999.png & prose noise.
        let encPure = await runQuery("image finder a png", .semantic, nil, 10)
        guard !encPure.contains("f-wrong-path"), !encPure.contains("f-wrong-ocr"),
              encPure.contains("f-target-apng"),
              encPure.contains("f-zh-finder-apng"),
              !encPure.contains("f-path-bpng"),
              !encPure.contains("en-literal") else {
            throw BenchError("Security Mode semantic 'image finder a png' failed: \(encPure)")
        }

        // Branch 2 (mixed facet + semantic in Security Mode): Finder sunset + bilingual "图片 sunset" + non-curated app "slack".
        let encFinderSunset = await runQuery("image finder sunset", .semantic, nil, 10)
        guard encFinderSunset.first == "h-finder-golden-hour",
              !encFinderSunset.contains("h-safari-golden-hour"),
              !encFinderSunset.contains("h-notes-sunset-prose") else {
            throw BenchError("Security Mode semantic 'image finder sunset' failed: \(encFinderSunset)")
        }

        let encZhSunset = await runQuery("图片 sunset", .semantic, nil, 10)
        guard encZhSunset.contains("h-finder-golden-hour"),
              encZhSunset.contains("h-safari-golden-hour"),
              !encZhSunset.contains("h-notes-sunset-prose") else {
            throw BenchError("Security Mode semantic '图片 sunset' suffered 300D/512D hijack or leaked text: \(encZhSunset)")
        }

        let encSlack = await runQuery("slack release deployment", .semantic, nil, 10)
        guard encSlack.first == "h-slack-deploy" else {
            throw BenchError("Security Mode semantic non-curated app 'slack release deployment' failed: \(encSlack)")
        }

        // Branch 3 (automatic full-query fallback in Security Mode): ranks Terminal crash #1.
        let encFallback = await runQuery("finder crash log", .semantic, nil, 10)
        guard encFallback.first == "h-terminal-crash" else {
            throw BenchError("Security Mode semantic 'finder crash log' fallback ranking failed: \(encFallback)")
        }

        // Bilingual Chinese app + Chinese semantic in Security Mode when Chinese embeddings exist.
        let hasChineseEmbedding = NLEmbedding.wordEmbedding(for: .simplifiedChinese) != nil
            || NLEmbedding.sentenceEmbedding(for: .simplifiedChinese) != nil
        if hasChineseEmbedding {
            for query in ["微信 发票", "微信发票"] {
                let encWechat = await runQuery(query, .semantic, nil, 10)
                guard encWechat.contains("h-wechat-receipt-zh"),
                      !encWechat.contains("h-notes-receipt-decoy") else {
                    throw BenchError("Security Mode semantic '\(query)' failed WeChat pre-filtering: \(encWechat)")
                }
            }
        }
        print("MEMOPT_SECURITY_HYBRID_FACET_OK")
    }

    private static func verifyFacetedIndexQueryPlans(dbPath: String) throws {
        let db = try Connection(dbPath, readonly: true)
        func explain(_ sql: String) throws -> String {
            var lines: [String] = []
            for row in try db.prepare("EXPLAIN QUERY PLAN \(sql)") {
                if let detail = row[3] as? String {
                    lines.append(detail)
                }
            }
            return lines.joined(separator: " | ")
        }

        let foldedPlan = try explain("SELECT id FROM ClipboardHistory WHERE \(DeckSQLManager.foldedSearchRowsSQL) LIMIT 2001")
        guard foldedPlan.contains("idx_clipboardhistory_folded_search") else {
            throw BenchError("folded candidate lookup scanned the history: \(foldedPlan)")
        }
        let distinctPlan = try explain(
            "SELECT DISTINCT app_path, app_name FROM ClipboardHistory WHERE is_encrypted = 0"
        )
        let looseSeekPlan = try explain(
            "SELECT app_path, app_name FROM ClipboardHistory WHERE is_encrypted = 0 AND app_path = '/System/Library/CoreServices/Finder.app' AND app_name > 'Finder' ORDER BY app_name ASC LIMIT 1"
        )
        let securityAppPathPlan = try explain(
            "SELECT app_path FROM ClipboardHistory WHERE app_path > '/Applications/Safari.app' ORDER BY app_path ASC LIMIT 1"
        )
        let appPathPlan = try explain(
            "SELECT id FROM ClipboardHistory WHERE app_path IN ('/System/Library/CoreServices/Finder.app') ORDER BY timestamp DESC, id DESC LIMIT 50"
        )
        let typePlan = try explain(
            "SELECT id FROM ClipboardHistory WHERE type IN ('public.png') ORDER BY timestamp DESC, id DESC LIMIT 50"
        )
        let todayPlan = try explain(
            "SELECT id FROM ClipboardHistory WHERE is_encrypted = 0 AND (timestamp >= 100 AND timestamp < 200) ORDER BY timestamp DESC, id DESC LIMIT 50"
        )
        let multiFallbackPlan = try explain(
            "SELECT id FROM ClipboardHistory WHERE is_encrypted = 0 AND (item_type IN ('image') OR search_text LIKE '%a%') ORDER BY timestamp DESC, id DESC LIMIT 500"
        )

        guard distinctPlan.contains("COVERING INDEX idx_clipboardhistory_plaintext_app_path_name"),
              looseSeekPlan.contains("COVERING INDEX idx_clipboardhistory_plaintext_app_path_name"),
              securityAppPathPlan.contains("COVERING INDEX idx_clipboardhistory_app_path_ts_id"),
              appPathPlan.contains("idx_clipboardhistory_app_path_ts_id"),
              typePlan.contains("idx_clipboardhistory_type_ts_id"),
              !todayPlan.contains("TEMP B-TREE"),
              !todayPlan.contains("idx_clipboardhistory_plaintext_app_path_name"),
              !multiFallbackPlan.contains("TEMP B-TREE"),
              !multiFallbackPlan.contains("idx_clipboardhistory_plaintext_app_path_name") else {
            throw BenchError(
                "unexpected query plans: distinct=\(distinctPlan) loose=\(looseSeekPlan) secApp=\(securityAppPathPlan) appPath=\(appPathPlan) type=\(typePlan) today=\(todayPlan) fallback=\(multiFallbackPlan)"
            )
        }
        print("MEMOPT_INDEX_PLANS_OK")
    }
}
#endif
