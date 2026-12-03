import Foundation
import Testing

/// Extension chosen when a text card is dragged to Finder or shared as a file.
@Suite("Smart filename extension")
struct SmartFilenameTests {
    private func fileExtension(_ text: String) -> String {
        SmartTextService.shared.generateSmartFilename(for: text).extension
    }

    @Test("Prose containing JSON keywords stays plain text")
    func proseWithJSONKeywordsIsText() {
        let notes = """
        Meeting notes for Monday
        "Owner": Alice from the platform team
        The flag defaults to true, becomes false when disabled, and null is never returned to callers.
        Wrap the config in {
          braces
        } when you paste it into the doc.
        """
        #expect(fileExtension(notes) == "txt")
    }

    @Test("Quoted phrase followed by a colon is not JSON")
    func quotedColonProseIsText() {
        let text = """
        He said "Ship it": that was the whole review.
        It was true. It was not false. The answer was null and void.
        [
        list of things
        ]
        """
        #expect(fileExtension(text) == "txt")
    }

    @Test("Only parseable JSON gets the .json extension", arguments: [
        #"{"a":1,"b":2}"#,
        #"[1, 2, {"k": null}]"#,
        "{\n  \"name\": \"deck\",\n  \"tags\": [\"a\", \"b\"]\n}",
    ])
    func validJSON(_ json: String) {
        #expect(fileExtension(json) == "json")
    }

    @Test("Text that opens like JSON but does not parse is never .json", arguments: [
        "{ this is just a note in braces }",
        "[draft] remember to call Bob: true story",
        "{\"unterminated\": \"value\"",
    ])
    func brokenJSONIsNotJSON(_ text: String) {
        #expect(fileExtension(text) != "json")
    }

    @Test("Unified diff is .patch even when the hunks contain code")
    func diffIsPatch() {
        let diff = """
        diff --git a/Foo.swift b/Foo.swift
        index 1111111..2222222 100644
        --- a/Foo.swift
        +++ b/Foo.swift
        @@ -1,3 +1,3 @@
        -let a = 1
        +let a = 2
         struct Foo {}
        """
        #expect(fileExtension(diff) == "patch")
    }

    @Test("XML declaration gives .xml")
    func xml() {
        #expect(fileExtension("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<root><a>1</a></root>") == "xml")
    }

    @Test("LilyPond score gives .ly")
    func lilyPond() {
        #expect(fileExtension("\\version \"2.24.0\"\n\\relative c' {\n  c d e f\n}") == "ly")
    }

    @Test("Swift source keeps .swift")
    func swiftSource() {
        let swift = """
        import Foundation

        struct Foo {
            let bar: Int
            func baz() -> Int { bar * 2 }
        }
        """
        #expect(fileExtension(swift) == "swift")
    }

    @Test("A bare URL becomes a .url file")
    func url() {
        #expect(fileExtension("https://example.com/path?query=1") == "url")
    }

    @Test("Short plain text is .txt")
    func plainText() {
        #expect(fileExtension("Hello world") == "txt")
    }

    @Test("Base filename never contains path separators or reserved characters")
    func baseNameIsSanitized() {
        let name = SmartTextService.shared.generateSmartFilename(for: "a/b\\c:d*e?f\"g<h>i|j and more").filename
        #expect(name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:*?\"<>|")) == nil)
    }
}

@Suite("JSON and YAML structural evidence")
struct StructuralEvidenceTests {
    @Test(arguments: [("{}", true), ("  \n [1]", true), ("\"a\": 1", false), ("", false), ("note {", false)])
    func opensJSONContainer(text: String, expected: Bool) {
        #expect(SmartTextService.opensJSONContainer(text) == expected)
    }

    @Test(arguments: [
        ("name: deck\nversion: 1", true),
        ("---\nname: deck", true),
        ("- name: a\n- name: b", true),
        ("Note: remember this\nAnother line without mapping", false),
        ("http://example.com\nhttps://example.org", false),
        ("  - apples\n  - pears", false),
    ])
    func yamlMappingLines(text: String, expected: Bool) {
        #expect(SmartTextService.hasYAMLMappingLines(text) == expected)
    }
}

@Suite("Smart filename edge cases")
struct SmartFilenameEdgeCaseTests {
    @Test("YAML with Windows line endings is still recognized as mappings")
    func crlfYAML() {
        #expect(SmartTextService.hasYAMLMappingLines("name: deck\r\nversion: 1\r\n"))
    }
}
