import Darwin
import Foundation
import JavaScriptCore
import Testing

/// The built-in "Strip Markdown" script runs on whatever is on the clipboard, with the user's
/// script timeout. Its regular expressions must not backtrack on large items, and the output
/// on ordinary Markdown must stay what it was.
@Suite("Strip Markdown default script")
struct StripMarkdownScriptTests {
    private static let serviceSource = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Deck/Features/Plugins/ScriptPluginService+ExampleScripts.swift")

    /// The script text of the `strip-markdown` entry in `createExampleScripts`, with the Swift
    /// string escapes and indentation undone.
    private static func scriptText() throws -> String {
        let source = try String(contentsOf: serviceSource, encoding: .utf8)
        let entry = try #require(source.range(of: #"directoryName: "strip-markdown""#))
        let open = try #require(source.range(of: "script: \"\"\"\n", range: entry.upperBound..<source.endIndex))
        let close = try #require(source.range(of: "\"\"\"", range: open.upperBound..<source.endIndex))
        return source[open.upperBound..<close.lowerBound]
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasPrefix("            ") ? String($0.dropFirst(12)) : String($0) }
            .joined(separator: "\n")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    private static func transform() throws -> (String) -> String? {
        let context = try #require(JSContext())
        context.evaluateScript(try scriptText())
        let function = try #require(context.objectForKeyedSubscript("transform"))
        try #require(!function.isUndefined)
        return { input in
            guard let result = function.call(withArguments: [input]), result.isString else { return nil }
            return result.toString()
        }
    }

    /// Input, and the output the script gave before its expressions were rewritten.
    private static let samples: [(name: String, input: String, output: String)] = [
        ("document", "# Title\n\nSome *emphasis*, **bold**, ~~gone~~ and `code` with a [link](http://a.b/c) and ![img](x.png) <https://example.com>.\n\n> quote line\n> second\n\n- item one\n- item two\n  1. nested\n\n2. numbered\n\n---\n\n| a | b |\n|---|:-:|\n| 1 | 2 |\n\n```js\nlet a = 1 < 2;\n```\n\nText with <b>tag</b> and \\*escaped\\* chars.\r\nLast line\r\n", "Title\n\nSome emphasis, bold, gone and code with a link and img https://example.com.\nquote line\nsecond\nitem one\nitem two\nnested\nnumbered\n\n  a   b  \n\n  1   2  \n\njs\nlet a = 1 < 2;\n\n\nText with tag and \\escaped\\ chars.\nLast line\n"),
        ("blank lines before list", "intro\n\n\n- one\n\n* two\n\n+ three\n\n\n1. four\n", "intro\none\ntwo\nthree\nfour\n"),
        ("consecutive rules", "***\n\n\n---\n\n___\n\ntext\n", "\ntext\n"),
        ("table separators", "|---|---|\n|---|---|\ntext\n\n:--|--:|\n\n  | - | - |  \n", "\n\ntext\n"),
        ("brackets and tags", "[a](b) ![c](d) [e] [f]( ) ![g] [h](i [j](k) <p class=\"x\">y</p> a < b > c <http://x.y> <mailto:a@b.c>\n", "a c [e] f ![g] h y a  c http://x.y mailto:a@b.c\n"),
        ("chinese", "## 标题\n\n- **加粗**与*斜体*，[链接](https://deck.app)\n> 引用\n", "标题\n加粗与斜体，链接\n引用\n")
    ]

    @Test("Ordinary Markdown comes out as it did before")
    func samplesKeepTheirOutput() throws {
        let transform = try Self.transform()
        for sample in Self.samples {
            #expect(transform(sample.input) == sample.output, "\(sample.name)")
        }
    }

    @Test("256 KiB inputs finish quickly")
    func largeInputsAreFast() throws {
        let transform = try Self.transform()
        let size = 256 * 1024
        func repeated(_ unit: String) -> String {
            String(String(repeating: unit, count: size / unit.count + 1).prefix(size))
        }
        let inputs: [(name: String, text: String)] = [
            ("spaces then x", String(repeating: " ", count: size - 1) + "x"),
            ("spaces", repeated(" ")),
            ("line breaks", repeated("\n")),
            ("crlf", repeated("\r\n")),
            ("spaces and line breaks", repeated(" \n")),
            ("line breaks then dash", repeated("\n") + "-"),
            ("one word", repeated("a")),
            ("stars", repeated("*")),
            ("underscores", repeated("_a")),
            ("pipes", repeated("|")),
            ("table cells", repeated("|-")),
            ("table rows", repeated("|-\n") + "x"),
            ("list markers", repeated("- ")),
            ("rules", repeated("---\n\n")),
            ("brackets", repeated("[")),
            ("images", repeated("![")),
            ("link starts", repeated("[a](")),
            ("angle brackets", repeated("<")),
            ("autolinks", repeated("<http://")),
            ("backticks", repeated("`")),
            ("mixed", repeated("a *b* _c_ `d` [e](f) ![g](h) <i> ~~j~~ | - 1. > # \\* \n \n--- \n|---|\n"))
        ]
        for input in inputs {
            let start = ContinuousClock.now
            let cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let output = transform(input.text)
            let cpuElapsed = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpuStart
            let elapsed = ContinuousClock.now - start
            #expect(output != nil, "\(input.name) did not return text")
            #expect(elapsed < .seconds(1), "\(input.name) took \(elapsed) wall time and \(cpuElapsed / 1_000_000) ms thread CPU time")
        }
    }
}
