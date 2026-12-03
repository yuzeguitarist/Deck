import AppKit
import Foundation
import Testing

/// Small helpers on String, Data, NSColor, Character and Int64.
@Suite("Core extensions")
struct ExtensionsTests {
    // MARK: Data

    @Test("SHA-256 of known inputs matches the reference digest", arguments: [
        ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
        ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
    ])
    func sha256Reference(input: String, expected: String) {
        #expect(Data(input.utf8).sha256Hex == expected)
    }

    @Test("Different data produces different digests")
    func differentDataDiffers() {
        #expect(Data("Test1".utf8).sha256Hex != Data("Test2".utf8).sha256Hex)
    }

    // MARK: URL normalisation

    @Test("Web URLs with a scheme are kept as written", arguments: [
        "https://www.example.com",
        "http://example.com",
        "https://sub.domain.com/path?query=value",
    ])
    func keepsSchemeURLs(text: String) {
        #expect(text.asCompleteURL()?.absoluteString == text)
    }

    @Test("A bare domain gets https", arguments: ["example.com", "www.example.com"])
    func bareDomainGetsHTTPS(text: String) {
        let url = text.asCompleteURL()
        #expect(url?.scheme == "https")
        #expect(url?.host == text)
    }

    @Test("localhost with a port defaults to http")
    func localhostGetsHTTP() {
        let url = "localhost:3000".asCompleteURL()
        #expect(url?.scheme == "http")
        #expect(url?.host == "localhost")
        #expect(url?.port == 3000)
    }

    @Test("Wrappers and trailing punctuation are stripped", arguments: [
        ("<https://example.com/path>", "https://example.com/path"),
        ("https://example.com。", "https://example.com"),
        ("https://example.com).", "https://example.com"),
    ])
    func stripsWrappers(text: String, expected: String) {
        #expect(text.asCompleteURL()?.absoluteString == expected)
    }

    @Test("Balanced parentheses in the path survive trimming")
    func keepsBalancedParentheses() {
        let text = "https://en.wikipedia.org/wiki/Function_(mathematics)"
        #expect(text.asCompleteURL()?.absoluteString == text)
    }

    @Test("Source file names, prose and blanks are not URLs", arguments: [
        "file.swift", "main.swift", "not a url", "just text", "123", "", "   ",
    ])
    func rejectsNonURLs(text: String) {
        #expect(text.asCompleteURL() == nil)
    }

    @Test("Whitespace before trailing punctuation or inside wrappers still rejects", arguments: [
        "https://example.com ,", "https://example.com \u{3002}", "( https://example.com foo )",
        "<https://example.com\nmore>", "https://example.com )",
    ])
    func whitespaceNextToStrippedCharactersRejects(text: String) {
        #expect(text.asCompleteURL() == nil)
    }

    @Test("Whitespace removed together with a wrapper is not part of the URL")
    func whitespaceInsideWrapperEdgesIsTrimmed() {
        #expect("( https://example.com )".asCompleteURL()?.absoluteString == "https://example.com")
    }

    @Test("A multi-megabyte code clip is rejected without scanning it for brackets")
    func longCodeIsNotURL() {
        let code = "func f() {\n" + String(repeating: "    let x = [1, 2, 3]\n", count: 200_000) + "}"
        #expect(code.asCompleteURL() == nil)
    }

    // MARK: Hex colour

    @Test("Valid hex colour strings are recognised", arguments: [
        "#FF0000", "#00ff00", "#ABC123", "#FFF", "#FFFFFFFF",
    ])
    func validHex(text: String) {
        #expect(text.isHexColor)
        #expect(text.hexColor != nil)
    }

    @Test("Invalid hex colour strings are rejected", arguments: [
        "FF0000", "#GG0000", "#FF", "#FF00", "not a color", "",
    ])
    func invalidHex(text: String) {
        #expect(!text.isHexColor)
        #expect(text.hexColor == nil)
    }

    @Test("Hex strings convert to the expected sRGB components", arguments: [
        ("#FF0000", 1.0, 0.0, 0.0),
        ("#FFF", 1.0, 1.0, 1.0),
        ("#000000", 0.0, 0.0, 0.0),
    ])
    func hexComponents(text: String, red: Double, green: Double, blue: Double) throws {
        let color = try #require(text.hexColor?.usingColorSpace(.sRGB))
        #expect(abs(Double(color.redComponent) - red) < 0.01)
        #expect(abs(Double(color.greenComponent) - green) < 0.01)
        #expect(abs(Double(color.blueComponent) - blue) < 0.01)
    }

    @Test("An 8-digit hex colour carries its alpha")
    func hexAlpha() throws {
        let color = try #require("#FF000080".hexColor?.usingColorSpace(.sRGB))
        #expect(abs(Double(color.alphaComponent) - 128.0 / 255.0) < 0.01)
    }

    @Test("Hex colours survive NSColor round-trips", arguments: ["#FF0000", "#00FF00", "#0000FF", "#123ABC"])
    func hexRoundTrip(hex: String) {
        #expect(NSColor(hex: hex).hexString == hex)
    }

    // MARK: Code snippet heuristic

    @Test("Short code lines in common languages are flagged as code", arguments: [
        "func test() {}", "struct Data {}", "import Foundation",
        "def hello():", "if __name__ == '__main__':",
        "function test() {}", "const x = 10;", "if (true) {}",
    ])
    func codeSnippets(text: String) {
        #expect(text.isCodeSnippet)
    }

    @Test("Ordinary sentences are not flagged as code", arguments: [
        "This is plain text", "Hello, World!", "Just a sentence.",
    ])
    func plainText(text: String) {
        #expect(!text.isCodeSnippet)
    }

    // MARK: Character

    @Test("CJK ideographs count as Chinese characters", arguments: ["中", "文", "测", "试"] as [Character])
    func chineseCharacters(char: Character) {
        #expect(char.isChineseCharacter)
    }

    @Test("Latin letters, digits, punctuation and kana do not", arguments: ["A", "b", "1", "!", "あ", "ア"] as [Character])
    func nonChineseCharacters(char: Character) {
        #expect(!char.isChineseCharacter)
    }

    // MARK: Date formatting

    @Test("A past timestamp renders relative text containing the elapsed amount")
    func relativeDateForPast() {
        let twoHoursAgo = Int64(Date().timeIntervalSince1970) - 2 * 3600
        let text = twoHoursAgo.relativeDate()
        // Unit wording is locale dependent; the amount is not.
        #expect(text.contains("2"))
    }

    @Test("formattedDate agrees with the shared short date-time formatter")
    func formattedDateMatchesFormatter() {
        let timestamp: Int64 = 1_701_619_200
        let expected = DeckFormatters.shortDateTime().string(from: Date(timeIntervalSince1970: 1_701_619_200))
        #expect(timestamp.formattedDate() == expected)
    }

    // MARK: Image sizing

    @Test("resizedSafely scales down preserving aspect ratio and never upscales", arguments: [
        (200.0, 100.0, 100.0, 100.0, 50.0),
        (50.0, 50.0, 100.0, 50.0, 50.0),
    ])
    func resizedSafely(width: Double, height: Double, maxSize: Double, expectedWidth: Double, expectedHeight: Double) throws {
        let image = NSImage(size: NSSize(width: width, height: height))
        let resized = try #require(image.resizedSafely(maxSize: CGFloat(maxSize)))
        #expect(resized.size.width == CGFloat(expectedWidth))
        #expect(resized.size.height == CGFloat(expectedHeight))
    }

    @Test("resizedSafely rejects an image with no size")
    func resizedSafelyZeroSize() {
        #expect(NSImage(size: .zero).resizedSafely(maxSize: 100) == nil)
    }
}
