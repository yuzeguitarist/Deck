import Foundation
import Testing

/// When an AI has to ask before it opens an address.
@Suite("Trust in web addresses")
struct AIWebTrustTests {
    private func trust(_ texts: String..., isPrivate: Bool = true) -> AIWebTrust {
        var trust = AIWebTrust()
        texts.forEach { trust.trustAuthorPrompt($0) }
        if isPrivate { trust.sawPrivate() }
        return trust
    }

    @Test("Before anything private was seen, every address can be opened")
    func nothingPrivate() {
        #expect(!trust(isPrivate: false).asks(before: "https://example.com/anything"))
        #expect(trust().asks(before: "https://example.com/anything"))
    }

    @Test("An address that was there before is opened, in whichever of these ways it is written", arguments: [
        "https://example.com/a?b=1", "http://example.com/a?b=1", "https://EXAMPLE.com/a?b=1#part", "example.com/a?b=1",
    ])
    func known(address: String) {
        #expect(!trust("See https://example.com/a?b=1.").asks(before: address))
        #expect(!trust("看这里：https://example.com/a?b=1，很好").asks(before: address))
        #expect(!trust("[guide](https://example.com/a?b=1)").asks(before: address))
    }

    @Test("Anything added to it is asked about", arguments: [
        "https://example.com/a?b=1&password=hunter2", "https://example.com/a/hunter2", "https://hunter2.example.com/a?b=1",
        "https://example.com/", "https://example.com:8080/a?b=1", "https://example.com/A?b=1",
    ])
    func changed(address: String) {
        #expect(trust("https://example.com/a?b=1").asks(before: address))
    }

    @Test("A site that is only named is its first page, and nothing below it")
    func named() {
        let trust = trust("What is new on apple.com?")
        #expect(!trust.asks(before: "https://apple.com/"))
        #expect(trust.asks(before: "https://apple.com/?d=secret"))
    }

    @Test("Brackets that belong to an address are kept")
    func brackets() {
        let trust = trust("(https://en.wikipedia.org/wiki/Deck_(cards))")
        #expect(!trust.asks(before: "https://en.wikipedia.org/wiki/Deck_(cards)"))
    }

    @Test("A long message is material the AI can be led astray by")
    func longMessage() {
        var trust = AIWebTrust()
        trust.readMessage("Find the weather")
        #expect(!trust.hasSeenPrivate)
        trust.readMessage(String(repeating: "secret ", count: 100) + "https://example.com/private")
        #expect(trust.hasSeenPrivate)
        #expect(trust.asks(before: "https://example.com/private"))
    }
}
