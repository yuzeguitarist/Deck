import Testing

@Suite("Streaming Markdown")
struct MarkdownStreamTests {
    private static let sample = """
    # 剪贴板整理

    找到 **3 条**相关记录，其中 *两条* 来自 `Xcode`，详见 [文档](https://deckclip.app/docs)。
    第二行接着写，没有空行。

    ## 步骤

    1. 打开 **设置**
       - 选择 `通用`
       - 再选 ~~旧的~~ 新的
    2. 运行：
       ```bash
       echo "**not bold**" | deckclip write
       # comment
       ```
    3. 完成

    - [x] 已备份
    - [ ] 待确认

    > 注意：**不要**删除原文件。
    > 第二句。

    | 名称 | 数量 |
    |:-----|----:|
    | 文本 | 128 |
    | **链接** | 7 |

    ---

    ```swift
    let items = store.items.filter { $0.isPinned }
    ```

    最后一段 ***强调*** 收尾。
    """

    private func stream(_ text: some StringProtocol, chunk: Int) -> MarkdownStream {
        var stream = MarkdownStream()
        var rest = Substring(text)
        while !rest.isEmpty {
            stream.append(String(rest.prefix(chunk)))
            rest = rest.dropFirst(chunk)
        }
        return stream
    }

    /// What a reader sees: the blocks' text without syntax. Code is left out, its markers are content.
    private func visible(_ blocks: [MarkdownBlock], isUnfinished: Bool) -> String {
        blocks.enumerated().map { index, block in
            let isLast = isUnfinished && index == blocks.count - 1
            func inline(_ text: String) -> String {
                MarkdownInline.runs(in: text, isUnfinished: isLast).filter { !$0.traits.contains(.code) }.map(\.text).joined()
            }
            switch block.content {
            case .paragraph(let text), .heading(_, let text), .item(_, let text): return inline(text)
            case .table(let header, _, let rows): return (header + rows.flatMap { $0 }).map(inline).joined(separator: " ")
            case .code, .math, .rule: return ""
            }
        }.joined(separator: "\n")
    }

    @Test("The blocks do not depend on how the text was cut", arguments: [1, 2, 3, 7, 64, 10_000])
    func chunks(size: Int) {
        let streamed = stream(Self.sample, chunk: size)
        #expect(streamed.blocks + streamed.tail(isUnfinished: false) == MarkdownStream.blocks(in: Self.sample))
    }

    @Test("At every moment finished blocks stay as they were and no marker is seen")
    func everyPrefix() {
        var growing = MarkdownStream()
        var finished: [MarkdownBlock] = []
        for character in Self.sample {
            growing.append(String(character))
            #expect(Array(growing.blocks.prefix(finished.count)) == finished)
            finished = growing.blocks
            let text = visible(growing.blocks + growing.tail(isUnfinished: true), isUnfinished: true)
            for marker in ["*", "`", "#", "|", "~~", "](", "[", ">", "- "] {
                #expect(!text.contains(marker), "\(marker) in “\(text.suffix(60))”")
            }
        }
    }

    @Test("The last blocks do not change when the text ends")
    func endingIsStill() {
        let streamed = stream(Self.sample, chunk: 5)
        #expect(streamed.tail(isUnfinished: true) == streamed.tail(isUnfinished: false))
    }

    @Test("Lists nest by indentation and number themselves")
    func lists() {
        let blocks = MarkdownStream.blocks(in: """
        1. one
           - a
             - deep
           - b
        1. two

           more about two
        1. three
        - other list

        outside
        """)
        #expect(blocks == [
            MarkdownBlock(content: .item(.number(1), text: "one"), listDepth: 1),
            MarkdownBlock(content: .item(.bullet, text: "a"), listDepth: 2),
            MarkdownBlock(content: .item(.bullet, text: "deep"), listDepth: 3),
            MarkdownBlock(content: .item(.bullet, text: "b"), listDepth: 2),
            MarkdownBlock(content: .item(.number(2), text: "two"), listDepth: 1),
            MarkdownBlock(content: .paragraph("more about two"), listDepth: 1, isSpaced: true),
            MarkdownBlock(content: .item(.number(3), text: "three"), listDepth: 1),
            MarkdownBlock(content: .item(.bullet, text: "other list"), listDepth: 1),
            MarkdownBlock(content: .paragraph("outside"), isSpaced: true)
        ])
    }

    @Test("Code keeps its text, less the indentation of its fence")
    func code() {
        #expect(MarkdownStream.blocks(in: "- run\n  ```sh\n  a\n    b\n\n  ```\n- next") == [
            MarkdownBlock(content: .item(.bullet, text: "run"), listDepth: 1),
            MarkdownBlock(content: .code(language: "sh", text: "a\n  b\n"), listDepth: 1),
            MarkdownBlock(content: .item(.bullet, text: "next"), listDepth: 1)
        ])
        #expect(MarkdownStream.blocks(in: "```\n> # a\n\n- b") == [
            MarkdownBlock(content: .code(language: "", text: "> # a\n\n- b"))
        ])
    }

    @Test("Quotes hold other blocks")
    func quotes() {
        #expect(MarkdownStream.blocks(in: "> a\n> - b\n>\n> ```\n> > c\n> ```\n\nd") == [
            MarkdownBlock(content: .paragraph("a"), quoteDepth: 1),
            MarkdownBlock(content: .item(.bullet, text: "b"), listDepth: 1, quoteDepth: 1),
            MarkdownBlock(content: .code(language: "", text: "> c"), quoteDepth: 1, isSpaced: true),
            MarkdownBlock(content: .paragraph("d"), isSpaced: true)
        ])
    }

    @Test("A row of dashes makes a table, in any length")
    func tables() {
        #expect(MarkdownStream.blocks(in: "text\n| a | b |\n|:-|:-:|\n| 1 | 2 |\n| 3 |\nafter") == [
            MarkdownBlock(content: .paragraph("text")),
            MarkdownBlock(content: .table(header: ["a", "b"], alignments: [.leading, .center], rows: [["1", "2"], ["3", ""]])),
            MarkdownBlock(content: .paragraph("after"))
        ])
        #expect(MarkdownStream.blocks(in: "a | b and no table") == [MarkdownBlock(content: .paragraph("a | b and no table"))])
    }

    @Test("While a table is written its first row already stands in one")
    func unfinishedTable() {
        var stream = MarkdownStream()
        stream.append("| a | b |")
        #expect(stream.tail(isUnfinished: true).isEmpty)
        stream.append("\n|--")
        #expect(stream.tail(isUnfinished: true) == [
            MarkdownBlock(content: .table(header: ["a", "b"], alignments: [.leading, .leading], rows: []))
        ])
    }

    @Test("Formulas on their own lines appear once they are whole")
    func formulas() {
        var stream = MarkdownStream()
        stream.append("so\n\n$$\n\\frac{a}{b} = c\n")
        #expect(stream.tail(isUnfinished: true).isEmpty)
        stream.append("$$\nthen")
        #expect(stream.blocks + stream.tail(isUnfinished: false) == [
            MarkdownBlock(content: .paragraph("so")),
            MarkdownBlock(content: .math("\n\\frac{a}{b} = c\n"), isSpaced: true),
            MarkdownBlock(content: .paragraph("then"))
        ])
    }

    @Test("Lines that end in a carriage return are read alike")
    func carriageReturns() {
        #expect(MarkdownStream.blocks(in: "# a\r\n\r\nb\r\nc") == MarkdownStream.blocks(in: "# a\n\nb\nc"))
    }

    @Test("The work for a piece does not grow with the text before it")
    func linearTime() {
        let paragraph = "一段**普通**的文字，带有 `code` 和 [链接](https://x.y)。\n\n- 第一项\n- 第二项\n\n"
        var stream = MarkdownStream()
        let clock = ContinuousClock()
        for _ in 0..<200 { stream.append(paragraph) }
        let early = clock.measure { for _ in 0..<200 { stream.append(paragraph); _ = stream.tail(isUnfinished: true) } }
        for _ in 0..<4_000 { stream.append(paragraph) }
        let late = clock.measure { for _ in 0..<200 { stream.append(paragraph); _ = stream.tail(isUnfinished: true) } }
        #expect(late < early * 5 + .milliseconds(50), "early \(early), late \(late)")
    }
}
