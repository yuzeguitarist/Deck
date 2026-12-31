// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Testing

@Suite("Markdown preview layout")
struct MarkdownPreviewLayoutTests {
    private func style(of needle: String, in markdown: String) throws -> NSParagraphStyle {
        try style(of: needle, in: MarkdownPreviewRenderer.render(markdown).attributedContent)
    }

    private func style(of needle: String, in text: NSAttributedString) throws -> NSParagraphStyle {
        let range = (text.string as NSString).range(of: needle)
        try #require(range.location != NSNotFound)
        return try #require(text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)
    }

    @Test("Every line of a list item begins where its text begins", arguments: ["- item", "1. item", "10. item", "- [x] item", "  - item"])
    func listsHang(line: String) throws {
        let style = try style(of: "item", in: line)
        #expect(style.tabStops.first?.location == style.headIndent)
        #expect(style.headIndent > style.firstLineHeadIndent)
    }

    @Test("Items with one and with two digits have their text at the same place")
    func numbersAlign() throws {
        let markdown = "9. nine\n10. ten"
        #expect(try style(of: "nine", in: markdown).headIndent == style(of: "ten", in: markdown).headIndent)
    }

    @Test("A table keeps its cells, its alignment and the text around it")
    func tables() throws {
        let markdown = "Before\n\n| Name | Sum |\n| :--- | ---: |\n| a | 1 |\n| b | 2 |\n\nAfter"
        let first = try #require(try style(of: "Name", in: markdown).textBlocks.first as? NSTextTableBlock)
        #expect(first.table.numberOfColumns == 2)
        #expect(try style(of: "2", in: markdown).alignment == .right)
        #expect(try style(of: "After", in: markdown).textBlocks.isEmpty)
        let text = MarkdownPreviewRenderer.render(markdown).attributedContent.string
        #expect(["Before", "Name", "Sum", "a", "1", "b", "2", "After"].allSatisfy(text.contains))
        #expect(!text.contains("|") && !text.contains("---"))
    }

    @Test("A table with many columns goes on below and keeps every column", arguments: [7, 11, 24])
    func wideTables(count: Int) throws {
        func row(_ name: String) -> String { "| " + (1...count).map { "\(name)\($0)" }.joined(separator: " | ") + " |" }
        let markdown = [row("head"), "|" + String(repeating: " --- |", count: count), row("cell")].joined(separator: "\n")
        let text = MarkdownPreviewRenderer.render(markdown).attributedContent
        let words = Set(text.string.split(whereSeparator: \.isNewline).map(String.init))
        #expect((1...count).allSatisfy { words.contains("head\($0)") && words.contains("cell\($0)") })
        let first = try #require(try style(of: "head2", in: text).textBlocks.first as? NSTextTableBlock)
        let last = try #require(try style(of: "head\(count)", in: text).textBlocks.first as? NSTextTableBlock)
        #expect(first.table !== last.table)
        #expect(first.table.numberOfColumns <= 6 && last.table.numberOfColumns <= 6)
    }

    @Test("The lines of a code block share one block, and two code blocks have two")
    func codeBlocks() throws {
        let text = MarkdownPreviewRenderer.render("```\nfirst\nsecond\n```\n\n```\nthird\n```").attributedContent
        let blocks = try ["first", "second", "third"].map { try #require(try style(of: $0, in: text).textBlocks.first) }
        #expect(blocks[0] === blocks[1])
        #expect(blocks[1] !== blocks[2])
    }

    @Test("A long document is laid out as a whole")
    func longDocument() {
        let markdown = String(repeating: "## Title\n\nSome text of a paragraph that goes on for a while, 也有中文。\n\n- one\n- two\n\n", count: 250)
        let text = MarkdownPreviewRenderer.render(markdown).attributedContent
        #expect(text.length > 15_000)
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 480, height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        #expect(layout.usedRect(for: container).height > 5_000)
    }
}

@Suite("Further lines of a Markdown list item")
struct MarkdownItemContinuationTests {
    @Test("An indented line belongs to the item above it")
    func continues() throws {
        let item = try #require(MarkdownLine.item("- **Name**  "))
        #expect(MarkdownLine.continues(item, "  What it does"))
        for other in ["", "What follows", "  - an item", "  > a quote", "  ```", "  ---", "  # Heading"] {
            #expect(!MarkdownLine.continues(item, other), "\(other)")
        }
    }

    @Test("It is in the paragraph of the item, so it stands under the text")
    func oneParagraph() {
        let text = MarkdownPreviewRenderer.render("- Name  \n  What it does\n- Next").attributedContent.string
        #expect(text.contains("Name\u{2028}What it does\n"))
    }
}
