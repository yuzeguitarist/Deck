import AppKit
import Testing

@Suite("Markdown lazy display blocks")
struct MarkdownLazyBlocksTests {
    private func texts(_ blocks: [MarkdownPreviewBlock]) -> [(String, Bool)] {
        blocks.compactMap { block in
            if case .text(let text) = block.content { return (text.string, block.isContinuation) }
            return nil
        }
    }

    @Test("Pieces rejoined with newlines reproduce each block; ids stay sequential")
    func splitIsLossless() {
        let paragraph = String(repeating: "word ", count: 40) + "\n"
        let long = String(repeating: paragraph, count: 400)
        let blocks = [
            MarkdownPreviewBlock(id: 0, content: .text(NSAttributedString(string: long))),
            MarkdownPreviewBlock(id: 1, content: .separator),
            MarkdownPreviewBlock(id: 2, content: .text(NSAttributedString(string: " \n\t "))),
            MarkdownPreviewBlock(id: 3, content: .text(NSAttributedString(string: "short"))),
        ]
        let display = MarkdownPreviewRenderer.lazyDisplayBlocks(blocks)
        #expect(display.map(\.id) == Array(0..<display.count))

        let pieces = texts(display)
        #expect(pieces.first?.1 == false)
        var rebuilt: [String] = []
        for (text, isContinuation) in pieces {
            if isContinuation { rebuilt[rebuilt.count - 1] += "\n" + text } else { rebuilt.append(text) }
        }
        #expect(rebuilt == [long, "short"], "whitespace-only blocks are dropped, others rejoin exactly")
        #expect(pieces.count > 10)
        #expect(pieces.allSatisfy { $0.0.utf16.count <= MarkdownPreviewRenderer.lazyTextPieceLength * 2 + paragraph.utf16.count })
    }

    @Test("A block with no line breaks is kept whole")
    func unbrokenBlock() {
        let line = String(repeating: "x", count: 20_000)
        let display = MarkdownPreviewRenderer.lazyDisplayBlocks([MarkdownPreviewBlock(id: 0, content: .text(NSAttributedString(string: line)))])
        #expect(texts(display).map(\.0) == [line])
    }

    @Test("Rendered documents with tables keep their tables")
    func tablesSurvive() {
        let markdown = String(repeating: "Paragraph text that is long enough.\n\n", count: 300) + "| a | b |\n|---|---|\n| 1 | 2 |\n"
        let result = MarkdownPreviewRenderer.render(markdown, preferInteractiveTables: true)
        #expect(result.containsTables)
        #expect(result.blocks.contains { if case .table = $0.content { return true } else { return false } })
    }
}
