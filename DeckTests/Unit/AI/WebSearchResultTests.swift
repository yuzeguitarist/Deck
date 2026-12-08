import Foundation
import Testing

/// What a web search answers with, taken apart.
@Suite("Web search results")
struct WebSearchResultTests {
    @Test("Fields and passages are read, without what stands for gaps")
    func reading() {
        let found = WebSearchResult.read("""
            Title: Swift 6.3 Released | Swift.org
            URL: https://www.swift.org/blog/swift-6.3-released/
            Published: 2026-03-24T10:00:00.000Z
            Author: Apple Inc.
            Highlights:
            # Swift 6.3

            ...

            Title: a line of its own is not a result of its own here


            Better C interoperability.

            ---

            Title: No date
            URL: https://example.com
            Published: N/A
            Author: N/A
            Highlights:
            Short
            """)
        #expect(found.count == 2)
        #expect(found.first?.title == "Swift 6.3 Released | Swift.org")
        #expect(found.first?.url == "https://www.swift.org/blog/swift-6.3-released/")
        #expect(found.first?.date == "2026-03-24")
        #expect(found.last == WebSearchResult(title: "No date", url: "https://example.com", date: nil, text: "Short"))
        #expect(!found.contains { $0.text.contains("...") })
        #expect(WebSearchResult.read("Nothing was found.").isEmpty)
    }
}
