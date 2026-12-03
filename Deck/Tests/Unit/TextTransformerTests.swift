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

    @Test("Escaping then unescaping HTML restores the original text")
    func htmlRoundTrip() throws {
        let original = "<p class=\"x\">Fish & 'Chips'</p>"
        let escaped = try #require(run(original, .escapeHtml))
        #expect(run(escaped, .unescapeHtml) == original)
    }

    @Test("Base64 round trip keeps non-ASCII text intact")
    func base64RoundTrip() throws {
        let original = "Deck 剪贴板 ✓"
        let encoded = try #require(run(original, .base64Encode))
        #expect(run(encoded, .base64Decode) == original)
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

    @Test("Stored transform codes are stable and decode from legacy Chinese names", arguments: TransformType.allCases)
    func codableRoundTrip(type: TransformType) throws {
        let encoded = try JSONEncoder().encode(type)
        #expect(String(decoding: encoded, as: UTF8.self) == "\"\(type.stableCode)\"")
        #expect(try JSONDecoder().decode(TransformType.self, from: encoded) == type)
        let legacy = try JSONEncoder().encode(type.rawValue)
        #expect(try JSONDecoder().decode(TransformType.self, from: legacy) == type)
    }

    @Test("An unknown transform code fails to decode")
    func unknownCodeFails() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(TransformType.self, from: Data("\"nope\"".utf8))
        }
    }
}
