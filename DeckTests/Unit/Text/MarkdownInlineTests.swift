import Testing

@Suite("Inline Markdown")
struct MarkdownInlineTests {
    /// Runs written down briefly: **strong**, /emphasis/, `code`, ~struck~, <label→address>, $formula$.
    private func shape(_ text: String, linksAddresses: Bool = false, isUnfinished: Bool = false) -> String {
        MarkdownInline.runs(in: text, linksAddresses: linksAddresses, isUnfinished: isUnfinished).map { run in
            var piece = run.isMath ? "$\(run.text)$" : run.text
            if run.traits.contains(.code) { piece = "`\(piece)`" }
            if run.traits.contains(.strikethrough) { piece = "~\(piece)~" }
            if run.traits.contains(.emphasis) { piece = "/\(piece)/" }
            if run.traits.contains(.strong) { piece = "**\(piece)**" }
            if let link = run.link { piece = "<\(piece)→\(link)>" }
            return piece
        }.joined()
    }

    @Test("Emphasis, code and links", arguments: [
        ("plain", "plain"),
        ("a **b** c", "a **b** c"),
        ("a *b* _c_", "a /b/ /c/"),
        ("***both***", "**/both/**"),
        ("**a *b* c**", "**a ****/b/**** c**"),
        ("~~gone~~", "~gone~"),
        ("`let x`", "`let x`"),
        ("`` a`b ``", "`a`b`"),
        ("**`code`**", "**`code`**"),
        ("[Deck](https://deckclip.app)", "<Deck→https://deckclip.app>"),
        ("[a **b**](https://x.y \"title\")", "<a →https://x.y><**b**→https://x.y>"),
        ("[wiki](https://x.y/a_(b))", "<wiki→https://x.y/a_(b)>"),
        ("![alt](https://x.y/a.png)", "<alt→https://x.y/a.png>"),
        ("<https://x.y>", "<https://x.y→https://x.y>"),
        ("a<br>b", "a\nb"),
        ("1 &lt; 2 &amp; 3", "1 < 2 & 3"),
        ("\\*not\\* \\`code\\`", "*not* `code`"),
        ("能量 $E = mc^2$ 守恒", "能量 $E = mc^2$ 守恒")
    ])
    func styles(text: String, expected: String) {
        #expect(shape(text) == expected)
    }

    @Test("Text that only looks like syntax stays text", arguments: [
        "2 * 3 * 4", "snake_case_name", "file_name.swift and other_name", "约 ~100 个，3~5 天", "a ** b", "[1] 参考", "array[0] = 1",
        "C:\\Users\\me", "$5 and $10", "x < y", "* ", "**", "`", "5 stars: *****", "AT&T"
    ])
    func literals(text: String) {
        #expect(shape(text) == text)
    }

    @Test("Emphasis works next to Chinese text and its punctuation", arguments: [
        ("这是**重点**内容", "这是**重点**内容"),
        ("**“重点”**是", "**“重点”**是"),
        ("请看**《手册》**。", "请看**《手册》**。"),
        ("使用`文件_名`参数", "使用`文件_名`参数")
    ])
    func chinese(text: String, expected: String) {
        #expect(shape(text) == expected)
    }

    @Test("Web addresses become links without the sentence's punctuation", arguments: [
        ("see https://x.y/a?b=1.", "see <https://x.y/a?b=1→https://x.y/a?b=1>."),
        ("(https://x.y/a)", "(<https://x.y/a→https://x.y/a>)"),
        ("https://x.y/a_(b)", "<https://x.y/a_(b)→https://x.y/a_(b)>"),
        ("访问https://deckclip.app查看", "访问<https://deckclip.app→https://deckclip.app>查看"),
        ("https://", "https://")
    ])
    func addresses(text: String, expected: String) {
        #expect(shape(text, linksAddresses: true) == expected)
    }

    @Test("Unfinished text runs on in the style it opened and shows no marker", arguments: [
        ("a **bo", "a **bo**"),
        ("a **", "a "),
        ("a **bold*", "a **bold**"),
        ("a **bold**", "a **bold**"),
        ("a *b", "a /b/"),
        ("a `co", "a `co`"),
        ("a `", "a "),
        ("a ``x`", "a `x`"),
        ("a ~~b", "a ~b~"),
        ("see [De", "see "),
        ("see [Deck]", "see "),
        ("see [Deck](https://deck", "see "),
        ("see [Deck](https://deckclip.app) now", "see <Deck→https://deckclip.app> now"),
        ("see <https://x", "see "),
        ("2 * 3", "2 * 3"),
        ("**a** and **b", "**a** and **b**")
    ])
    func unfinished(text: String, expected: String) {
        #expect(shape(text, isUnfinished: true) == expected)
    }

    @Test("Only links to the web and to mail can be opened", arguments: [
        ("https://example.com/a?b=c", true), ("HTTP://example.com", true), ("mailto:a@example.com", true),
        ("file:///Applications/Calculator.app", false), ("javascript:alert(1)", false), ("x-apple.systempreferences:", false), ("/etc/hosts", false), ("", false)
    ])
    func addresses(link: String, isOpened: Bool) {
        #expect((MarkdownInline.address(of: link) != nil) == isOpened)
    }

    @Test("Long runs of markers take linear time")
    func adversarial() {
        for unit in ["*a_", "**a ", "[", "`a ``b ", "a**b*", "~~a", "![", "<"] {
            let text = String(repeating: unit, count: 4_000)
            let clock = ContinuousClock()
            let time = clock.measure { _ = MarkdownInline.runs(in: text) }
            #expect(time < .seconds(2), "\(unit) took \(time)")
        }
    }
}
