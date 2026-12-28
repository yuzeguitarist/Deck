import Testing

@Suite("Markdown for other apps")
struct MarkdownExportTests {
    private let text = """
    ## Title

    **Bold** and <tag> `a < b`
    next line

    1. one
       - a
       - b
    2. two

    > quoted

    | k | v |
    |---|--:|
    | x | 1 |

    ```
    if a < b && c {}
    ```
    """

    @Test("HTML nests lists and quotes, closes what it opens and escapes text")
    func html() {
        #expect(MarkdownExport.html(text) == """
        <h2>Title</h2><p><strong>Bold</strong> and &lt;tag&gt; <code>a &lt; b</code><br>next line</p>\
        <ol><li>one<ul><li>a</li><li>b</li></ul></li><li>two</li></ol><blockquote><p>quoted</p></blockquote>\
        <table border="1" cellspacing="0" cellpadding="4"><tr><th>k</th><th align="right">v</th></tr><tr><td>x</td><td align="right">1</td></tr></table>\
        <pre style="font-family: ui-monospace, Menlo, monospace"><code>if a &lt; b &amp;&amp; c {}</code></pre>
        """)
    }

    @Test("A link cannot leave its attribute")
    func links() {
        #expect(MarkdownExport.html("[a](https://x.y/\"onclick=)") == "<p><a href=\"https://x.y/&quot;onclick=\">a</a></p>")
    }

    @Test("Plain text has no syntax, and code is only the code")
    func plainText() {
        #expect(MarkdownExport.plainText(text) == """
        Title

        Bold and <tag> a < b
        next line

        1. one
          - a
          - b
        2. two

        quoted

        k\tv
        x\t1

        if a < b && c {}
        """)
        #expect(MarkdownExport.plainText("```sql\nselect 1;\n```") == "select 1;")
    }

    @Test("Rules and tables bring no lines of their own", arguments: ["---", "***", "___", "- - -", "----------"])
    func plainTextDrawsNothing(rule: String) {
        #expect(MarkdownExport.plainText("a\n\n\(rule)\n\nb") == "a\n\n---\n\nb")
        let cell = String(repeating: "long ", count: 20) + "end"
        let table = "| k | v | w |\n|---|---|---|\n| x | \(cell) | 1 |"
        #expect(MarkdownExport.plainText("\(table)\n\n\(rule)\n\nb") == "k\tv\tw\nx\t\(cell)\t1\n\n---\n\nb")
    }

    @Test("A link to something on this Mac is only its text")
    func localLinks() {
        #expect(MarkdownExport.html("[a](file:///etc/hosts) [b](https://example.com)") == "<p>a <a href=\"https://example.com\">b</a></p>")
    }
}
