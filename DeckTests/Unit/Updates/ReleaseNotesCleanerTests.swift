import Foundation
import Testing

/// The notes of a release as GitHub has them, made by scripts/release/notes.py since 1.4.7.
@Suite("Release notes in the update window")
struct ReleaseNotesCleanerTests {
    private let body = """
    <p align="center">
      <a href="https://deckclip.app/download"><img width="1024" alt="Deck" src="Deck.webp" /></a>
    </p>

    ---

    <!-- deck-notes:zh-cn -->
    ## 更新说明 v1.4.7

    ### 新增

    - **启动更快**
      打开 Deck 的时间更短。

    <!-- deck-notes:en -->
    ## Release Notes v1.4.7

    ### New

    - **Shorter start**
      Deck opens sooner.
    """

    @Test("Readers get their own language", arguments: ["zh-Hans", "zh-Hant", "zh-Hans-CN"])
    func chinese(language: String) throws {
        let notes = try #require(ReleaseNotesCleaner.clean(body, language: language))
        #expect(notes.hasPrefix("## 更新说明 v1.4.7"))
        #expect(notes.hasSuffix("打开 Deck 的时间更短。"))
    }

    @Test("English is for everyone else", arguments: ["en", "de", "ja", "fr", "ko"])
    func english(language: String) throws {
        let notes = try #require(ReleaseNotesCleaner.clean(body, language: language))
        #expect(notes.hasPrefix("## Release Notes v1.4.7"))
        #expect(notes.hasSuffix("Deck opens sooner."))
    }

    @Test("Notes that mix the languages stay whole, without the banner")
    func mixedLanguages() {
        let mixed = "<p align=\"center\">\n  <img />\n</p>\n\n---\n\n## Release Notes v1.4.6\n\n- **启动更快**  \n  **Shorter start**"
        #expect(ReleaseNotesCleaner.clean(mixed, language: "en") == "## Release Notes v1.4.6\n\n- **启动更快**  \n  **Shorter start**")
        #expect(ReleaseNotesCleaner.clean("- A fix", language: "zh-Hans") == "- A fix")
    }

    @Test("A release in one language shows it to everyone")
    func oneLanguage() {
        let english = "<!-- deck-notes:en -->\n- A fix"
        #expect(ReleaseNotesCleaner.clean(english, language: "zh-Hans") == "- A fix")
    }

    @Test("No notes", arguments: [nil, "", " \n", "<p align=\"center\">\n</p>\n\n---\n"])
    func nothing(body: String?) {
        #expect(ReleaseNotesCleaner.clean(body, language: "en") == nil)
    }
}
