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
        (.jsonFormat, #"{"b":1,"a":2}"#, "{\n  \"b\": 1,\n  \"a\": 2\n}"),
        (.jsonFormat, "true", "true"),
        (.jsonFormat, "", nil),
        (.urlEncode, "a b&c=d?e+f", "a%20b%26c%3Dd%3Fe%2Bf"),
        (.urlEncode, "path/中文", "path/%E4%B8%AD%E6%96%87"),
        (.urlDecode, "a%20b%26c", "a b&c"),
        (.urlDecode, "100%", "100%"),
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

        // JSON keeps keys, numbers and strings as written; only the layout changes.
        (.jsonFormat, #"{"name":"Deck","tags":["a","b"],"meta":{},"none":[ ]}"#,
         "{\n  \"name\": \"Deck\",\n  \"tags\": [\n    \"a\",\n    \"b\"\n  ],\n  \"meta\": {},\n  \"none\": []\n}"),
        (.jsonFormat, #"{"n":1.10,"e":1E+2,"big":12345678901234567890,"huge":1e400,"zero":-0.0}"#,
         "{\n  \"n\": 1.10,\n  \"e\": 1E+2,\n  \"big\": 12345678901234567890,\n  \"huge\": 1e400,\n  \"zero\": -0.0\n}"),
        (.jsonFormat, #"{"a":1,"a":2}"#, "{\n  \"a\": 1,\n  \"a\": 2\n}"),
        (.jsonFormat, #"{"u":"https:\/\/deck.app","e":"\u00e9\ud83d\ude00","lone":"\ud800"}"#,
         "{\n  \"u\": \"https:\\/\\/deck.app\",\n  \"e\": \"\\u00e9\\ud83d\\ude00\",\n  \"lone\": \"\\ud800\"\n}"),
        (.jsonFormat, #"{"a,b:[c]{d}":"x\"y"}"#, "{\n  \"a,b:[c]{d}\": \"x\\\"y\"\n}"),
        (.jsonFormat, "{\r\n\t\"a\" :\r\n [1,\r\n2]\r\n}\r\n", "{\n  \"a\": [\n    1,\n    2\n  ]\n}"),
        (.jsonFormat, "{}", "{}"),
        (.jsonFormat, "[ ]", "[]"),
        (.jsonFormat, "[[],{}]", "[\n  [],\n  {}\n]"),
        (.jsonFormat, " null ", "null"),
        (.jsonFormat, "\u{FEFF}{\"a\":1}", "{\n  \"a\": 1\n}"),
        (.jsonFormat, #"{"a":1,}"#, "{\n  \"a\": 1\n}"),
        (.jsonFormat, "[1,]", "[\n  1\n]"),
        (.jsonFormat, "   ", nil),
        (.jsonFormat, #"{"a":1 "b":2}"#, nil),
        (.jsonFormat, "[1 2]", nil),
        (.jsonFormat, "[,]", nil),
        (.jsonFormat, "[1,,2]", nil),
        (.jsonFormat, #"{"a"}"#, nil),
        (.jsonFormat, #"{"a":}"#, nil),
        (.jsonFormat, "{'a':1}", nil),
        (.jsonFormat, "[1]]", nil),
        (.jsonFormat, "[[1]", nil),
        (.jsonFormat, "[1] [2]", nil),
        (.jsonFormat, "01", nil),
        (.jsonFormat, "+1", nil),
        (.jsonFormat, "1.", nil),
        (.jsonFormat, "-", nil),
        (.jsonFormat, "NaN", nil),
        (.jsonFormat, "tru", nil),
        (.jsonFormat, "truex", nil),
        (.jsonFormat, "\"tab\there\"", nil),
        (.jsonFormat, #""\x""#, nil),
        (.jsonFormat, #""\u12""#, nil),
        (.jsonFormat, #""open"#, nil),
        (.jsonMinify, "{\n  \"name\": \"Deck\",\n  \"tags\": [\"a\", \"b\"],\n  \"price\": 1.50\n}", #"{"name":"Deck","tags":["a","b"],"price":1.50}"#),
        (.jsonMinify, #"{"z":1,"y":2,"x":3,"w":4,"v":5,"u":6}"#, #"{"z":1,"y":2,"x":3,"w":4,"v":5,"u":6}"#),
        (.jsonMinify, #"{ "text" : "a  b\tc", "n" : 1e5, "k" : 1, "k" : 2 }"#, #"{"text":"a  b\tc","n":1e5,"k":1,"k":2}"#),
        (.jsonMinify, #"{"u":"https:\/\/deck.app","e":"\u00e9"}"#, #"{"u":"https:\/\/deck.app","e":"\u00e9"}"#),
        (.jsonMinify, "[\r\n  [ ],\r\n  { }\r\n]", "[[],{}]"),
        (.jsonMinify, "\u{FEFF}[1, 2]", "[1,2]"),
        (.jsonMinify, "[1, 2,]", "[1,2]"),
        (.jsonMinify, "", nil),
        (.jsonMinify, "[1 2]", nil),

        // Base64 decoding takes URL-safe text, missing padding and wrapped lines.
        (.base64Decode, "eyJ1c2VyIjoiWm_DqyJ9", #"{"user":"Zoë"}"#),
        (.base64Decode, "eyJ1c2VyIjoiWm/DqyJ9", #"{"user":"Zoë"}"#),
        (.base64Decode, "RGVjaw", "Deck"),
        (.base64Decode, "YQ", "a"),
        (.base64Decode, "YWI", "ab"),
        (.base64Decode, "8J-YgA", "😀"),
        (.base64Decode, "SGVsbG8s\r\nIFdvcmxkIQ==\r\n", "Hello, World!"),
        (.base64Decode, " SGVs bG8= ", "Hello"),
        (.base64Decode, "", ""),
        (.base64Decode, "Hello", nil),
        (.base64Decode, "SGVsbG8==", nil),
        (.base64Decode, "SGVsbG8", "Hello"),
        (.base64Decode, "YQ=", nil),
        (.base64Decode, "AA=A", nil),
        (.base64Decode, "====", nil),
        (.base64Decode, "   ", nil),
        (.base64Decode, "YR==", nil),
        (.base64Decode, "SGVs*G8=", nil),
        (.base64Decode, "AAAA", "\0\0\0"),

        // Percent-decoding keeps what it cannot decode and still decodes the rest.
        (.urlDecode, "https://x.com/?q=%E4%BD%A0&n=100%&r=%zz", "https://x.com/?q=你&n=100%&r=%zz"),
        (.urlDecode, "%E4%BD%A0%FF%C3", "你%FF%C3"),
        (.urlDecode, "%e4%bd%a0%C3%A9", "你é"),
        (.urlDecode, "%F0%9F%98%80%F0%9F%98", "😀%F0%9F%98"),
        (.urlDecode, "%ED%A0%80%C0%AF", "%ED%A0%80%C0%AF"),
        (.urlDecode, "%%20%2", "% %2"),
        (.urlDecode, "a+b%2Bc %2525", "a+b+c %25"),
        (.urlDecode, "x%00y", "x\0y"),
        (.urlDecode, "", ""),

        // A reference is replaced even when a combining mark follows it, and a bulk replace would miss it.
        (.escapeHtml, "<\u{301}&\u{301}'\u{308}\"\u{200D}>\u{323}", "&lt;\u{301}&amp;\u{301}&#39;\u{308}&quot;\u{200D}&gt;\u{323}"),
        (.unescapeHtml, "&lt;\u{301}&amp;\u{301}", "<\u{301}&\u{301}"),
        (.unescapeHtml, "caf&eacute; &copy; 2024 &mdash; &euro;5 &hellip; &rarr; &Omega;&hearts;", "café © 2024 — €5 … → Ω♥"),
        (.unescapeHtml, "&apos;a&apos; &#39;b&#39; &#x27;c&#X27;", "'a' 'b' 'c'"),
        (.unescapeHtml, "&#233;&#xE9;&#x1F600;&#128512;&#00065;&#x00041;", "éé😀😀AA"),
        (.unescapeHtml, "&#128;&#150;&#151;&#146;&#159;", "€–—’Ÿ"),
        (.unescapeHtml, "&#160;&#xA0;&nbsp;", "   "),
        (.unescapeHtml, "&#38;lt; &#38;#38; &amp;#38;", "&lt; &#38; &#38;"),
        (.unescapeHtml, "AT&T &unknown; &#0; &#xD800; &#x110000; &#99999999999999999999; &amp &lt &; &#; &#x; &#xZZ; &NBSP;", "AT&T &unknown; &#0; &#xD800; &#x110000; &#99999999999999999999; &amp &lt &; &#; &#x; &#xZZ; &NBSP;"),
        (.unescapeHtml, "a &gt; b\r\n&quot;c&quot;", "a > b\r\n\"c\""),

        // Lines split at CRLF, LF or CR. Sorting ignores case and accents; a final line break stays final.
        (.lineSort, "banana\nApple\ncherry", "Apple\nbanana\ncherry"),
        (.lineSort, "Zebra\napple\nBanana", "apple\nBanana\nZebra"),
        (.lineSort, "b\nB\na\nA\n", "a\nA\nb\nB\n"),
        (.lineSort, "b\nB\nb\nB", "b\nB\nb\nB"),
        (.lineSort, "zèbre\nÉcole\navion\nété", "avion\nÉcole\nété\nzèbre"),
        (.lineSort, "ä\nz\na", "ä\na\nz"),
        (.lineSort, "苹果\nbanana\nApple", "Apple\nbanana\n苹果"),
        (.lineSort, "b\n\na\n", "\na\nb\n"),
        (.lineSort, "b\na\n", "a\nb\n"),
        (.lineSort, "c\r\nb\r\na", "a\r\nb\r\nc"),
        (.lineSort, "c\r\nB\r\na\r\n", "a\r\nB\r\nc\r\n"),
        (.lineSort, "c\rb\ra", "a\rb\rc"),
        (.lineSort, "pear\r\nfig\napple", "apple\r\nfig\r\npear"),
        (.lineSort, "", ""),
        (.lineSort, "\n", "\n"),
        (.lineDedupe, "x\ny\nx\n", "x\ny\n"),
        (.lineDedupe, "a\n\nb\n\nc", "a\n\nb\nc"),
        (.lineDedupe, "a\n\nb\n", "a\n\nb\n"),
        (.lineDedupe, "\n\n", "\n"),
        (.lineDedupe, "a\r\nb\r\na\r\nb", "a\r\nb"),
        (.lineDedupe, "x\r\ny\r\nx\r\n", "x\r\ny\r\n"),
        (.lineDedupe, "a\rb\ra", "a\rb"),
        (.lineDedupe, "Apple\napple\napple \napple", "Apple\napple\napple "),
        (.lineDedupe, "", ""),

        // Word boundaries: acronyms stay together, nothing is inserted next to an existing separator.
        (.camelToSnake, "HTTPServerError", "http_server_error"),
        (.camelToSnake, "XMLHttpRequest", "xml_http_request"),
        (.camelToSnake, "userID", "user_id"),
        (.camelToSnake, "parseJSON", "parse_json"),
        (.camelToSnake, "URLSession", "url_session"),
        (.camelToSnake, "HTMLParser2Go", "html_parser2_go"),
        (.camelToSnake, "base64Encode", "base64_encode"),
        (.camelToSnake, "aBC", "a_bc"),
        (.camelToSnake, "ID", "id"),
        (.camelToSnake, "SCREAMING_SNAKE", "screaming_snake"),
        (.camelToSnake, "My_Type", "my_type"),
        (.camelToSnake, "_fooBar", "_foo_bar"),
        (.camelToSnake, "__init__", "__init__"),
        (.camelToSnake, "Hello World", "hello world"),
        (.camelToSnake, "fooBar\nBazQux", "foo_bar\nbaz_qux"),
        (.camelToSnake, "fooBar\r\n\r\nBaz", "foo_bar\r\n\r\nbaz"),
        (.camelToSnake, "ÜberStraße", "über_straße"),
        (.camelToSnake, "", ""),
        (.snakeToCamel, "MAX_RETRY_COUNT", "maxRetryCount"),
        (.snakeToCamel, "HTTP_server", "httpServer"),
        (.snakeToCamel, "first_name\nlast_name", "firstName\nlastName"),
        (.snakeToCamel, "a_b\r\n\r\nc_d", "aB\r\n\r\ncD"),
        (.snakeToCamel, "_private_var", "privateVar"),
        (.snakeToCamel, "__init__", "init"),
        (.snakeToCamel, "_", "_"),
        (.snakeToCamel, "__", "__"),
        (.snakeToCamel, "my__var_", "myVar"),
        (.snakeToCamel, "user_id_2", "userId2"),
        (.snakeToCamel, "user_ID", "userId"),
        (.snakeToCamel, "Already_Camel", "AlreadyCamel"),
        (.snakeToCamel, "ünï_cödé", "ünïCödé"),
        (.snakeToCamel, "", ""),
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

    @Test("Reformatting JSON never changes the value it describes, and format and minify agree")
    func jsonLayoutKeepsValues() throws {
        let documents = [
            #"{"name":"Deck","tags":["clipboard","mac"],"version":1.10,"meta":{}}"#,
            #"[1,2.5,-3e2,true,false,null,"s",[],{},[[]],[{"a":[{}]}]]"#,
            #"{"城市":"東京","emoji":"😀","escaped":"\u00e9\n\t\"\\\/","empty":"","spaces":"  a  b  "}"#,
            "  {\r\n\t\"a\" : [ 1 ,\n 2 ] ,\r\n \"b\" : { \"c\" : null }\r\n}  ",
            #""just a string""#, "12.50", "true",
        ]
        func parsed(_ text: String) throws -> NSObject {
            try #require(JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]) as? NSObject)
        }
        for document in documents {
            let formatted = try #require(run(document, .jsonFormat), "\(document)")
            let minified = try #require(run(document, .jsonMinify), "\(document)")
            #expect(try parsed(formatted).isEqual(parsed(document)), "\(document)")
            #expect(try parsed(minified).isEqual(parsed(document)), "\(document)")
            #expect(run(formatted, .jsonMinify) == minified, "\(document)")
            #expect(run(minified, .jsonFormat) == formatted, "\(document)")
            #expect(run(formatted, .jsonFormat) == formatted, "\(document)")
            #expect(!minified.contains("\n"), "\(document)")
        }
    }

    @Test("JSON nested deeper than the indentation limit is minified but not formatted")
    func jsonDepthLimit() throws {
        func nested(_ depth: Int) -> String { String(repeating: "[", count: depth) + String(repeating: "]", count: depth) }
        let limit = JSONReformatter.maxPrettyDepth
        let formatted = try #require(run(nested(limit), .jsonFormat))
        #expect(formatted.hasPrefix("[\n  [\n    ["))
        #expect(run(nested(limit + 1), .jsonFormat) == nil)
        #expect(run(nested(5000), .jsonMinify) == nested(5000))
    }

    @Test("Sorting and removing duplicates keep the line break style and a final line break", arguments: ["\n", "\r\n", "\r"])
    func lineBreaksSurvive(lineBreak: String) throws {
        let lines = ["pear", "", "Apple", "fig", "apple", "Fig", "pear", "fig"]
        for type in [TransformType.lineSort, .lineDedupe] {
            for finalBreak in [false, true] {
                let text = lines.joined(separator: lineBreak) + (finalBreak ? lineBreak : "")
                let expected = try #require(run(lines.joined(separator: "\n") + (finalBreak ? "\n" : ""), type))
                let result = try #require(run(text, type))
                #expect(result.replacingOccurrences(of: lineBreak, with: "\n") == expected, "\(type.stableCode), final break \(finalBreak)")
                #expect(result.hasSuffix(lineBreak) == finalBreak)
                #expect(run(result, type) == result, "\(type.stableCode) is idempotent")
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

    @Test("Unsigned and signed milliseconds can predate the first 13-digit timestamp",
          arguments: [-946_684_800, 946_684_800, 1_000_000_000])
    func earlyMilliseconds(seconds: Int) throws {
        let expected = try #require(run(String(seconds), .timestampToDate))
        #expect(run(String(seconds * 1000), .timestampToDate) == expected)
    }

    @Test("Explicit units resolve ambiguous dates and allow fractional timestamps")
    func explicitTimestampUnits() throws {
        for seconds in [-1.25, 0, 7.875, 1000000.5] {
            let expected = try #require(run(String(seconds), .timestampToDate))
            #expect(run(" \(seconds)s\n", .timestampToDate) == expected)
            #expect(run("\(seconds * 1000) ms", .timestampToDate) == expected)
        }
        #expect(run("1000", .timestampToDate) != run("1000ms", .timestampToDate))
    }

    @Test("Timestamps must fit the four-digit local calendar year")
    func timestampBounds() throws {
        let calendar = Calendar(identifier: .gregorian)
        let start = Int(try #require(calendar.date(from: DateComponents(year: 1))).timeIntervalSince1970)
        let end = Int(try #require(calendar.date(from: DateComponents(year: 10000))).timeIntervalSince1970)
        #expect(run("\(start)", .timestampToDate) == "0001-01-01 00:00:00")
        #expect(run("\(end - 1)", .timestampToDate) == "9999-12-31 23:59:59")
        for seconds in [start - 1, end] {
            #expect(run("\(seconds)s", .timestampToDate) == nil)
            #expect(run("\(seconds * 1000)", .timestampToDate) == nil)
            #expect(run("\(seconds * 1000)ms", .timestampToDate) == nil)
            #expect(run("\(seconds)", .timestampToDate) == run("\(seconds)ms", .timestampToDate))
        }
        for input in ["NaN", "inf", "1e308", "ms", "1ss", "3min"] {
            #expect(run(input, .timestampToDate) == nil)
        }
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
