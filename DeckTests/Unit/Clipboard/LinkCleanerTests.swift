import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers

/// Copying a link should paste without tracking parameters, but never change where it leads.
@Suite("Link tracking cleanup")
struct LinkCleanerTests {
    private func cleaned(_ text: String) -> String? {
        let result = SmartTextService.shared.cleanTrackingParams(from: text)
        return result.didClean ? result.cleaned : nil
    }

    nonisolated static let cleaningCases: [(String, String)] = [
        ("https://example.com/page?id=123&ref=chapter&source=book&from=2&si=7&tracking=order&utm_source=mail&fbclid=ad",
         "https://example.com/page?id=123&ref=chapter&source=book&from=2&si=7&tracking=order"),
        ("https://example.com/search?mc_id=12&gclid_mode=exact&_gallery=grid&utm_variant=blue&ttclid=ad",
         "https://example.com/search?mc_id=12&gclid_mode=exact&_gallery=grid&utm_variant=blue"),
        ("https://youtu.be/dQw4w9WgXcQ?t=42&si=share&is=share&list=PL123",
         "https://youtu.be/dQw4w9WgXcQ?t=42&list=PL123"),
        ("https://www.instagram.com/reel/abc/?igsh=share#comments",
         "https://www.instagram.com/reel/abc/#comments"),
        ("https://www.bilibili.com/video/BV123?p=2&vd_source=user&spm_id_from=share&buvid=device&unique_k=user&share_session_id=share&t=42&cid=123",
         "https://www.bilibili.com/video/BV123?p=2&t=42&cid=123"),
        ("https://open.spotify.com/track/example?si=share&context=spotify%3Aalbum%3Aabc",
         "https://open.spotify.com/track/example?context=spotify%3Aalbum%3Aabc"),
        ("https://www.tiktok.com/@account/video/123?_r=1&_t=share&share_iid=device&t=42",
         "https://www.tiktok.com/@account/video/123?t=42"),
        ("https://item.taobao.com/item.htm?id=123&spm=a2141.1.2.3&scm=1007&skuId=456",
         "https://item.taobao.com/item.htm?id=123&skuId=456"),
        ("https://youtube.com.example.org/?si=chapter&fbclid=ad",
         "https://youtube.com.example.org/?si=chapter"),
        ("https://例子.example/路径?next=%2fpage%3fa%3d1%26b%3d2&%55TM_source=mail&q=C%2b%2B+test&q=中文&flag&empty=#章节",
         "https://例子.example/路径?next=%2fpage%3fa%3d1%26b%3d2&q=C%2b%2B+test&q=中文&flag&empty=#章节"),
    ]

    @Test("Tracking parameters are removed and functional ones are kept", arguments: cleaningCases)
    func removesTracking(dirty: String, expected: String) {
        #expect(cleaned(dirty) == expected)
    }

    nonisolated static let untouchedCases: [String] = [
        "https://example.com/file?X-Amz-Signature=abc&utm_source=mail",
        "https://example.com/file?utm_source=mail&%73ig=a%2Bb",
        "https://example.com/?token=a%2Bb&invite=123#access",
        "https://example.com/?utm_source=mail;id=123",
        "https://example.com/#anchor?utm_source=mail",
        "https://example.com/?utm_source=mail\nSee chapter 2",
        "https://example.com/?utm_source=mail extra text",
        "https://example.com/?id=123&si=7&igsh=control&vd_source=branch",
        "https://example.com/page?id=1",
    ]

    @Test("Signed links, ambiguous text and clean links are left exactly as copied", arguments: untouchedCases)
    func leavesUntouched(text: String) {
        #expect(cleaned(text) == nil)
    }

    // MARK: - Pasteboard

    private static let dirty = "https://example.com/deck-copy-fixture?ref=chapter&source=manual&utm_source=fixture#section"
    private static let clean = "https://example.com/deck-copy-fixture?ref=chapter&source=manual#section"
    private static let title = "Deck clipboard fixture link"
    private static let titleType = NSPasteboard.PasteboardType("public.url-name")

    private static func legacyType(_ name: String) throws -> NSPasteboard.PasteboardType {
        let tag = UTTagClass(rawValue: "com.apple.nspboard-type")
        let type = try #require(UTType(tag: name, tagClass: tag, conformingTo: .data))
        return .init(type.identifier)
    }

    private func linkItem(url: String = LinkCleanerTests.dirty, text: String? = nil) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setString(url, forType: .URL)
        item.setString(text ?? url, forType: .string)
        return item
    }

    private func withBoard(_ body: (NSPasteboard) throws -> Void) rethrows {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try body(board)
    }

    private func write(_ items: [NSPasteboardItem], to board: NSPasteboard) {
        board.clearContents()
        board.writeObjects(items)
    }

    @Test("A Safari link copy is cleaned in every format it carries")
    func cleansSafariCopy() throws {
        let appleURL = try Self.legacyType("Apple URL pasteboard type")
        let webURLs = try Self.legacyType("WebURLsWithTitlesPboardType")
        try withBoard { board in
            let item = linkItem()
            item.setString(Self.title, forType: Self.titleType)
            item.setPropertyList([Self.dirty, ""], forType: appleURL)
            item.setPropertyList([[Self.dirty], [Self.title]], forType: webURLs)
            let types = Set(item.types)
            write([item], to: board)

            #expect(ClipboardLinkCleaner.cleanedChangeCount(board, changeCount: board.changeCount) != nil)

            let result = try #require(board.pasteboardItems?.first)
            #expect(Set(result.types) == types)
            #expect(result.string(forType: .URL) == Self.clean)
            #expect(result.string(forType: .string) == Self.clean)
            #expect(result.string(forType: Self.titleType) == Self.title)
            #expect(result.propertyList(forType: appleURL) as? [String] == [Self.clean, ""])
            #expect(result.propertyList(forType: webURLs) as? [[String]] == [[Self.clean], [Self.title]])
            let urls = board.readObjects(forClasses: [NSURL.self]) as? [NSURL]
            #expect(urls?.map(\.absoluteString) == [Self.clean])

            let generation = board.changeCount
            #expect(ClipboardLinkCleaner.cleanedChangeCount(board, changeCount: generation) == nil)
            #expect(board.changeCount == generation)
        }
    }

    @Test("A link whose text is a display title keeps the title")
    func keepsDisplayTitle() {
        withBoard { board in
            let item = linkItem(text: Self.title)
            item.setString(Self.title, forType: Self.titleType)
            write([item], to: board)

            #expect(ClipboardLinkCleaner.cleanedChangeCount(board, changeCount: board.changeCount) != nil)
            #expect(board.string(forType: .string) == Self.title)
            #expect(board.string(forType: .URL) == Self.clean)
        }
    }

    @Test("The page a link was copied from is preserved")
    func keepsSourcePage() {
        withBoard { board in
            let item = linkItem()
            let sourceType = NSPasteboard.PasteboardType("org.chromium.source-url")
            item.setString("https://example.org/publishing-page", forType: sourceType)
            write([item], to: board)

            #expect(ClipboardLinkCleaner.cleanedChangeCount(board, changeCount: board.changeCount) != nil)
            #expect(board.string(forType: sourceType) == "https://example.org/publishing-page")
            #expect(board.string(forType: .string) == Self.clean)
        }
    }

    @Test("Plain-text-only and URL-only copies keep their single format", arguments: [
        NSPasteboard.PasteboardType.string, .URL,
    ])
    func singleFormat(type: NSPasteboard.PasteboardType) {
        withBoard { board in
            let item = NSPasteboardItem()
            item.setString(Self.dirty, forType: type)
            write([item], to: board)

            #expect(ClipboardLinkCleaner.cleanedChangeCount(board, changeCount: board.changeCount) != nil)
            #expect(board.pasteboardItems?.first?.types == [type])
            #expect(board.string(forType: type) == Self.clean)
        }
    }

    @Test("Copies that are not a plain tracked link are not modified")
    func leavesOtherCopiesAlone() throws {
        let webURLs = try Self.legacyType("WebURLsWithTitlesPboardType")
        withBoard { board in
            var candidates: [(String, [NSPasteboardItem])] = []

            candidates.append(("untracked link", [linkItem(text: "https://example.com/another-page")]))
            candidates.append(("signed link", [linkItem(url: Self.dirty.replacingOccurrences(of: "#section", with: "&X-Amz-Signature=v#section"))]))
            candidates.append(("plain sentence", [linkItem(url: "not a link", text: "just some words utm_source=x")]))

            let conflicting = linkItem()
            conflicting.setPropertyList([["https://example.com/another-page"], [Self.title]], forType: webURLs)
            candidates.append(("conflicting alias", [conflicting]))

            let rich = linkItem()
            rich.setString("<a href=\"\(Self.dirty)\">\(Self.title)</a>", forType: .html)
            candidates.append(("rich html", [rich]))

            let attachment = NSPasteboardItem()
            attachment.setData(Data(repeating: 9, count: 600 * 1024), forType: .png)
            candidates.append(("link plus image item", [linkItem(), attachment]))

            let largeTitle = linkItem()
            largeTitle.setString(String(repeating: "a", count: 600 * 1024), forType: Self.titleType)
            candidates.append(("oversized payload", [largeTitle]))

            for (name, items) in candidates {
                write(items, to: board)
                let generation = board.changeCount
                #expect(ClipboardLinkCleaner.cleanedChangeCount(board, changeCount: generation) == nil, Comment(rawValue: name))
                #expect(board.changeCount == generation, Comment(rawValue: name))
            }
        }
    }

    @Test("A cleaned link reports its owned generation and a no-op leaves the next copy alone")
    func reportsOnlyAnOwnedRewrite() throws {
        try withBoard { board in
            write([linkItem()], to: board)
            let original = board.changeCount
            let rewritten = try #require(ClipboardLinkCleaner.cleanedChangeCount(board, changeCount: original))
            #expect(rewritten != original)
            #expect(rewritten == board.changeCount)
            #expect(board.string(forType: .URL) == Self.clean)

            let newer = linkItem(url: "https://example.com/next-page")
            write([newer], to: board)
            let latest = board.changeCount
            #expect(latest != rewritten)
            #expect(ClipboardLinkCleaner.cleanedChangeCount(board, changeCount: rewritten) == nil)
            #expect(ClipboardLinkCleaner.cleanedChangeCount(board, changeCount: latest) == nil)
            #expect(board.changeCount == latest)
            #expect(board.string(forType: .URL) == newer.string(forType: .URL))
        }
    }

    @Test("A newer copy is not overwritten by a stale cleanup")
    func staleChangeCountIsIgnored() {
        withBoard { board in
            write([linkItem()], to: board)
            let stale = board.changeCount
            let newer = linkItem(url: Self.dirty.replacingOccurrences(of: "ref=chapter", with: "ref=newer"))
            write([newer], to: board)
            let latest = board.changeCount

            #expect(ClipboardLinkCleaner.cleanedChangeCount(board, changeCount: stale) == nil)
            #expect(board.changeCount == latest)
            #expect(board.string(forType: .URL) == newer.string(forType: .URL))
        }
    }
}
