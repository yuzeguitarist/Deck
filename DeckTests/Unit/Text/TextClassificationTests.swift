import Foundation
import Testing

/// Markdown detection, inline calculator and tracking-parameter cleanup.
@Suite("Markdown, calculator and link cleanup")
struct TextClassificationTests {
    private let service = SmartTextService.shared

    // MARK: Markdown

    @Test("Markdown syntax is recognised", arguments: [
        "# Main Title\n## Subtitle\n\nThis is **bold** text with a [link](https://example.com)",
        "This is **bold text** in markdown",
        "Check out [this link](https://example.com) for more info.\n\nAlso see **[another link](https://test.com)** here.",
        "# Code Example\n\nHere's some code:\n```swift\nlet x = 10\n```\n\nAnd **more** text here.",
        "- Item 1\n- Item 2\n- Item 3",
        "- [x] done",
    ])
    func detectsMarkdown(text: String) {
        #expect(service.isMarkdown(text))
    }

    @Test("JSON and plain sentences are not Markdown", arguments: [
        "{\n    \"name\": \"test\",\n    \"value\": 123\n}",
        "This is just plain text without any markdown syntax.",
    ])
    func rejectsMarkdown(text: String) {
        #expect(!service.isMarkdown(text))
    }

    // MARK: Calculator

    @Test("Arithmetic expressions are evaluated with correct precedence", arguments: [
        ("123 + 456", 579.0),
        ("1000 - 234", 766.0),
        ("25 * 4", 100.0),
        ("100 / 4", 25.0),
        ("2 + 3 * 4", 14.0),
        ("(2 + 3) * 4", 20.0),
    ])
    func calculates(expression: String, expected: Double) {
        #expect(service.detectAndCalculate(expression)?.result == expected)
    }

    @Test("Decimal operands are supported")
    func calculatesDecimals() throws {
        let result = try #require(service.detectAndCalculate("3.14 * 2"))
        #expect(abs(result.result - 6.28) < 1e-9)
    }

    @Test("Prose and file paths are not treated as math", arguments: [
        "This is not a math expression",
        "/usr/local/bin/python3",
    ])
    func rejectsNonMath(text: String) {
        #expect(service.detectAndCalculate(text) == nil)
    }

    // MARK: Tracking parameters

    @Test("Tracking parameters are removed and real parameters are kept", arguments: [
        ("https://example.com/page?utm_source=google&utm_medium=cpc&id=123", ["utm_source", "utm_medium"], "id=123"),
        ("https://example.com/article?fbclid=IwAR123456&ref=share", ["fbclid"], "ref=share"),
        ("https://item.taobao.com/item.htm?id=123&spm=a2141.1.2.3&scm=1007", ["spm", "scm"], "id=123"),
    ])
    func cleansTracking(url: String, removed: [String], kept: String) {
        let result = service.cleanTrackingParams(from: url)
        #expect(result.original == url)
        #expect(result.didClean)
        for name in removed {
            #expect(!result.cleaned.contains(name))
        }
        #expect(result.cleaned.contains(kept))
    }

    @Test("A URL without tracking parameters is returned unchanged")
    func leavesCleanURLAlone() {
        let url = "https://example.com/page?id=123&name=test"
        let result = service.cleanTrackingParams(from: url)
        #expect(!result.didClean)
        #expect(result.cleaned == url)
    }

    @Test("Text that is not a URL is returned unchanged")
    func leavesNonURLAlone() {
        let text = "This is not a URL"
        let result = service.cleanTrackingParams(from: text)
        #expect(!result.didClean)
        #expect(result.cleaned == text)
    }
}
