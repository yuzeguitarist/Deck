import Testing

@Suite("Markdown code fences")
struct MarkdownCodeFenceTests {
    @Test("The closing fence needs the same marker and at least the opening length",
          arguments: ["`", "~"], [3, 4, 17, 256])
    func closingFenceMatchesOpening(marker: String, length: Int) throws {
        let marks = String(repeating: marker, count: length)
        let otherMarks = String(repeating: marker == "`" ? "~" : "`", count: length)
        let fence = try #require(MarkdownCodeFence(opening: marks + " swift"))

        #expect(fence.info == " swift")
        #expect(fence.closes(on: marks))
        #expect(fence.closes(on: marks + marker + " \t"))
        #expect(!fence.closes(on: String(marks.dropLast())))
        #expect(!fence.closes(on: otherMarks))
        #expect(!fence.closes(on: marks + " trailing text"))
    }

    @Test("Short fences remain literal and only tildes allow backticks in their info")
    func openingFenceGrammar() {
        #expect(MarkdownCodeFence(opening: "`` swift") == nil)
        #expect(MarkdownCodeFence(opening: "~~ swift") == nil)
        #expect(MarkdownCodeFence(opening: "``` info `literal`") == nil)
        #expect(MarkdownCodeFence(opening: "~~~ info `literal`")?.info == " info `literal`")
    }

    @Test("Fence-like lines preserve literal content until a valid close", arguments: ["`", "~"])
    func plainTextKeepsFenceState(marker: String) {
        let marks = String(repeating: marker, count: 4)
        let short = String(marks.dropLast())
        let input = "\(marks) swift\n# inside\n\(short)\n\(marks) not a close\n\(marks)\n# outside"
        let expected = "# inside\n\(short)\n\(marks) not a close\noutside\n"
        #expect(MarkdownPreviewRenderer.plainText(input) == expected)
    }
}
