import Foundation
import Testing

/// Formula detection and plain-text rendering used by previews and copy.
@Suite("LaTeX preview and plain-text copy")
struct LaTeXPreviewTests {
    nonisolated private static let displayMath = """
    \\[
    x = \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}
    \\]
    """

    @Test("Inline, bare and display formulas are detected", arguments: [
        "能量公式 $E = mc^2$",
        "\\sqrt{x}",
        "\\frac{a}{b}",
        "$$\n\\frac{a}{b} = c\n$$",
    ])
    func detectsLaTeX(text: String) {
        #expect(LaTeXPreviewRenderer.containsLaTeX(text))
    }

    @Test("A formula inside a code fence is not treated as LaTeX")
    func skipsCodeFence() {
        let fenced = "```swift\nlet formula = \"$E = mc^2$\"\n```"
        #expect(!LaTeXPreviewRenderer.containsLaTeX(fenced))
    }

    @Test("Rendering keeps surrounding text and converts the fraction")
    func rendersInlineFraction() {
        let rendered = LaTeXPreviewRenderer.renderPlainText("速度 $v = \\frac{s}{t}$ 很重要").string
        #expect(rendered.contains("速度"))
        #expect(rendered.contains("很重要"))
        #expect(!rendered.contains("\\frac"))
        #expect(rendered.contains("⁄") || rendered.contains("─"))
    }

    @Test("Common macros are converted to symbols and no raw commands remain")
    func rendersCommonMacros() {
        let rendered = LaTeXPreviewRenderer.renderPlainText("""
        \\sqrt{x}
        \\frac{a}{b}
        \(Self.displayMath)
        \\[
            \\mathcal{L}(\\bm{x},\\bm{\\lambda},\\bm{\\nu})
            = f(\\bm{x}) + \\sum_{i=1}^{m} \\lambda_i h_i(\\bm{x}).
        \\]
        """).string
        for symbol in ["√", "±", "∑", "ℒ", "λ", "ν"] {
            #expect(rendered.contains(symbol), "missing \(symbol)")
        }
        for command in ["\\sqrt", "\\frac", "\\mathcal", "\\bm"] {
            #expect(!rendered.contains(command), "left over \(command)")
        }
    }

    @Test("TeX source with a matrix and preamble prefers the formula preview over code")
    func texSourceRoutesToLaTeXPreview() {
        let source = """
        \\[
        \\sum_{i=1}^{n} i = \\frac{n(n+1)}{2}
        \\]

        \\[
        A =
        \\begin{pmatrix}
            2 & -1 & 0 \\\\
            -1 & 2 & -1 \\\\
            0 & -1 & 2
        \\end{pmatrix}.
        \\]

        \\usepackage[a4paper,margin=1in]{geometry}
        \\usepackage{amsmath,amssymb,amsthm}
        \\usepackage{mathtools}
        \\usepackage{bm}
        """
        #expect(LaTeXPreviewRenderer.containsLaTeX(source))
        #expect(LaTeXPreviewRenderer.shouldPreferLaTeXPreview(overCodeDetectionFor: source))
        #expect(SmartTextService.shared.detectCodeLanguage(in: source) == nil)

        let rendered = LaTeXPreviewRenderer.renderPlainText(source).string
        #expect(rendered.contains("∑"))
        #expect(rendered.contains("-1"))
        #expect(!rendered.contains("\\begin{pmatrix}"))
        #expect(!rendered.contains("\\end{pmatrix}"))
        #expect(!rendered.contains("\\frac"))
    }

    @Test("Markdown copy renders formulas but leaves code spans and fences untouched")
    func markdownCopyPreservesCode() {
        let markdown = """
        Derivation:

        \(Self.displayMath)

        - Inline code stays literal: `$E = mc^2$` and `\\sqrt{x}`
        - Prose formula $E = mc^2$ becomes readable
        - Sum $\\sum_{i=1}^{n} i = \\frac{n(n+1)}{2}$ becomes readable

        ```tex
        \\[
        y = \\frac{a}{b}
        \\]
        ```
        """
        let copied = MarkdownPreviewRenderer.plainText(markdown)
        #expect(copied.contains("x = (-b ± √(b² - 4ac))⁄(2a)"))
        #expect(copied.contains("E = mc²"))
        #expect(copied.contains("∑ᵢ₌₁ⁿ i = (n(n+1))⁄(2)"))
        #expect(copied.contains("$E = mc^2$"))
        #expect(copied.contains("\\sqrt{x}"))
        #expect(copied.contains("y = \\frac{a}{b}"))
        #expect(!copied.contains("`"))
        #expect(!copied.contains("\\[\nx = \\frac"))
    }

    @Test("Markdown and LaTeX only mark a Character prefix as truncated when they omit text",
          arguments: ["😀", "👩‍💻", "e\u{301}"])
    func previewsRespectCharacterLimit(grapheme: String) {
        let markdown = MarkdownPreviewRenderer.render(grapheme, maxLength: 1)
        #expect(!markdown.isTruncated)
        #expect(markdown.attributedContent.string == MarkdownPreviewRenderer.render(grapheme).attributedContent.string)

        let latex = LaTeXPreviewRenderer.renderPlainText(grapheme, maxLength: 1).string
        #expect(latex == LaTeXPreviewRenderer.renderPlainText(grapheme).string)

        let clippedMarkdown = MarkdownPreviewRenderer.render(grapheme + "omitted", maxLength: 1)
        #expect(clippedMarkdown.isTruncated)
        #expect(clippedMarkdown.attributedContent.string.hasPrefix(grapheme))
        #expect(clippedMarkdown.attributedContent.string.contains("…"))
        #expect(!clippedMarkdown.attributedContent.string.contains("omitted"))

        let clippedLaTeX = LaTeXPreviewRenderer.renderPlainText(grapheme + "omitted", maxLength: 1).string
        #expect(clippedLaTeX.hasPrefix(grapheme))
        #expect(clippedLaTeX.contains("…"))
        #expect(!clippedLaTeX.contains("omitted"))

        let forceTruncated = MarkdownPreviewRenderer.render(grapheme, maxLength: 1, forceTruncated: true)
        #expect(forceTruncated.isTruncated)
        #expect(forceTruncated.attributedContent.string.contains("…"))
    }
}
