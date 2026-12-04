import Foundation
import Testing

/// One-tap text conversions offered on a clipboard card.
@Suite("Text transformer")
struct TextTransformerTests {
    private func run(_ text: String, _ type: TransformType) -> String? {
        TextTransformer.shared.transform(text, type: type)
    }

    nonisolated static let cases: [(TransformType, String, String?)] = [
        (.jsonMinify, "{ \"a\" : 1,\n \"b\" : [1, 2] }", #"{"a":1,"b":[1,2]}"#),
        (.jsonMinify, "\"text\"", "\"text\""),
        (.jsonMinify, "42", "42"),
        (.jsonMinify, "{not json}", nil),
        (.jsonFormat, #"{"b":1,"a":2}"#, "{\n  \"a\" : 2,\n  \"b\" : 1\n}"),
        (.jsonFormat, "true", "true"),
        (.jsonFormat, "", nil),
        (.urlEncode, "a b&c=d?e+f", "a%20b%26c%3Dd%3Fe%2Bf"),
        (.urlEncode, "path/中文", "path/%E4%B8%AD%E6%96%87"),
        (.urlDecode, "a%20b%26c", "a b&c"),
        (.urlDecode, "100%", nil),
        (.base64Encode, "Deck", "RGVjaw=="),
        (.base64Encode, "你好", "5L2g5aW9"),
        (.base64Decode, "RGVjaw==", "Deck"),
        (.base64Decode, "!!!", nil),
        (.base64Decode, "/w==", nil),
        (.camelToSnake, "myVariableName", "my_variable_name"),
        (.camelToSnake, "MyType", "my_type"),
        (.camelToSnake, "alreadysnake", "alreadysnake"),
        (.snakeToCamel, "my_variable_name", "myVariableName"),
        (.snakeToCamel, "single", "single"),
        (.uppercase, "Deck 1", "DECK 1"),
        (.lowercase, "DeCk", "deck"),
        (.trim, "  \n hello \t\n", "hello"),
        (.escapeHtml, "<a href=\"x\">Tom & 'Jerry'</a>", "&lt;a href=&quot;x&quot;&gt;Tom &amp; &#39;Jerry&#39;&lt;/a&gt;"),
        (.unescapeHtml, "&lt;b&gt;Tom &amp; &quot;J&quot; &#39;x&#39;&nbsp;y&lt;/b&gt;", "<b>Tom & \"J\" 'x' y</b>"),
        (.unescapeHtml, "&amp;lt; &amp;nbsp; &amp;amp; &lt;", "&lt; &nbsp; &amp; <"),
        (.md5Hash, "hello", "5d41402abc4b2a76b9719d911017c592"),
        (.md5Hash, "", "d41d8cd98f00b204e9800998ecf8427e"),
        (.lineSort, "banana\napple\ncherry", "apple\nbanana\ncherry"),
        (.lineDedupe, "a\nb\na\nc\nb", "a\nb\nc"),
        (.reverseText, "abc 你好", "好你 cba"),
    ]

    @Test("Each transform maps input to the expected output", arguments: cases)
    func transforms(type: TransformType, input: String, expected: String?) {
        #expect(run(input, type) == expected)
    }

    @Test("Base64, URL and HTML round trips preserve the original UTF-8 bytes", arguments: [0, 1, 10, 42] as [UInt64])
    func encodingRoundTrips(seed: UInt64) throws {
        let fragments = [
            "\0", "\n", "\r\n", "\t", " ", "剪贴板", "e\u{301}", "é", "👩‍💻", "🇹🇼", "א",
            "<", ">", "&", "\"", "'", "%", "&=?", "a+b/c", "&lt;", "&amp;", "&nbsp;", "&amp;lt;", "&#39;", "&unknown;",
        ]
        let conversions: [(encode: TransformType, decode: TransformType)] = [
            (.base64Encode, .base64Decode), (.urlEncode, .urlDecode), (.escapeHtml, .unescapeHtml),
        ]
        var random = SplitMix64(state: seed)
        for example in 0..<128 {
            var original = ""
            let length = Int.random(in: 0...48, using: &random)
            for _ in 0..<length {
                if Bool.random(using: &random) {
                    original += fragments[Int.random(in: fragments.indices, using: &random)]
                } else {
                    let value = UInt32.random(in: 0...0x10FFFF, using: &random)
                    original.unicodeScalars.append(Unicode.Scalar(value) ?? "\u{FFFD}")
                }
            }
            for conversion in conversions {
                let context: Comment = "seed \(seed), example \(example), transform \(conversion.encode.stableCode)"
                let encoded = try #require(run(original, conversion.encode), context)
                let decoded = try #require(run(encoded, conversion.decode), context)
                try #require(decoded.utf8.elementsEqual(original.utf8), context)
            }
        }
    }

    @Test("Seconds and milliseconds timestamps give the same date")
    func timestampUnits() throws {
        let seconds = try #require(run("1700000000", .timestampToDate))
        let millis = try #require(run(" 1700000000000\n", .timestampToDate))
        #expect(seconds == millis)
        #expect(seconds.wholeMatch(of: /\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}/) != nil)
        #expect(seconds.hasPrefix("2023-11-1"))
    }

    @Test("Non-numeric text is not a timestamp")
    func timestampRejectsText() {
        #expect(run("yesterday", .timestampToDate) == nil)
    }

    nonisolated static let persistedCases: [(TransformType, String, String)] = [
        (.jsonFormat, "json_format", "JSON 格式化"),
        (.jsonMinify, "json_minify", "JSON 压缩"),
        (.urlEncode, "url_encode", "URL 编码"),
        (.urlDecode, "url_decode", "URL 解码"),
        (.base64Encode, "base64_encode", "Base64 编码"),
        (.base64Decode, "base64_decode", "Base64 解码"),
        (.camelToSnake, "camel_to_snake", "驼峰转下划线"),
        (.snakeToCamel, "snake_to_camel", "下划线转驼峰"),
        (.timestampToDate, "timestamp_to_date", "时间戳转日期"),
        (.uppercase, "uppercase", "转大写"),
        (.lowercase, "lowercase", "转小写"),
        (.trim, "trim", "去除空白"),
        (.escapeHtml, "escape_html", "HTML 转义"),
        (.unescapeHtml, "unescape_html", "HTML 反转义"),
        (.md5Hash, "md5", "MD5 哈希"),
        (.lineSort, "line_sort", "行排序"),
        (.lineDedupe, "line_dedupe", "行去重"),
        (.reverseText, "reverse_text", "反转文本"),
    ]

    @Test("Every transform has a distinct persistence fixture")
    func persistenceFixturesCoverAllTransforms() {
        #expect(Self.persistedCases.count == TransformType.allCases.count)
        #expect(Set(Self.persistedCases.map(\.0)) == Set(TransformType.allCases))
        #expect(Set(Self.persistedCases.map(\.1)).count == Self.persistedCases.count)
    }

    @Test("Stored transform codes are stable and decode from legacy Chinese names", arguments: persistedCases)
    func codableRoundTrip(type: TransformType, code: String, legacyName: String) throws {
        let encoded = try JSONEncoder().encode(type)
        #expect(String(decoding: encoded, as: UTF8.self) == "\"\(code)\"")
        #expect(try JSONDecoder().decode(TransformType.self, from: encoded) == type)
        let uppercaseCode = try JSONEncoder().encode(code.uppercased())
        #expect(try JSONDecoder().decode(TransformType.self, from: uppercaseCode) == type)
        let legacy = try JSONEncoder().encode(legacyName)
        #expect(try JSONDecoder().decode(TransformType.self, from: legacy) == type)
    }

    @Test("An unknown transform code fails to decode")
    func unknownCodeFails() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(TransformType.self, from: Data("\"nope\"".utf8))
        }
    }
}
