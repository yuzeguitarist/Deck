import Foundation
import Testing

/// An install link takes a plugin from the store's releases without asking, and from anywhere else only when the
/// person agrees.
@Suite("Where an install link takes a plugin from")
struct PluginStoreSourceTests {
    @Test("The store's releases are known", arguments: [
        "https://github.com/yuzeguitarist/deck-plugins/releases/download/plugins/hex-to-rgb-1.0.0.zip",
        "HTTPS://GitHub.com/yuzeguitarist/deck-plugins/releases/download/plugins/to-camel-case-2.1.0.zip",
        "https://github.com:443/yuzeguitarist/deck-plugins/releases/download/plugins/a-1.zip",
    ])
    func store(address: String) throws {
        #expect(PluginStoreSource.isStore(try #require(URL(string: address))))
    }

    @Test("Any other address is not the store", arguments: [
        "https://example.com/plugin.zip",
        "http://github.com/yuzeguitarist/deck-plugins/releases/download/plugins/a-1.zip",
        "https://github.com.example.com/yuzeguitarist/deck-plugins/releases/download/plugins/a-1.zip",
        "https://examplegithub.com/yuzeguitarist/deck-plugins/releases/download/plugins/a-1.zip",
        "https://github.com@example.com/yuzeguitarist/deck-plugins/releases/download/plugins/a-1.zip",
        // A name and a password before the host, written in two parts so the secret scan does not take it for one.
        "https://name:" + "word@github.com/yuzeguitarist/deck-plugins/releases/download/plugins/a-1.zip",
        "https://github.com:8443/yuzeguitarist/deck-plugins/releases/download/plugins/a-1.zip",
        "https://github.com/someone/deck-plugins/releases/download/plugins/a-1.zip",
        "https://github.com/yuzeguitarist/deck-plugins-copy/releases/download/plugins/a-1.zip",
        "https://github.com/yuzeguitarist/deck-plugins/releases/download/../../../someone/other/releases/download/x/a-1.zip",
        "https://github.com/yuzeguitarist/deck-plugins/releases/download/%2e%2e/%2e%2e/someone/a-1.zip",
        "https://github.com/yuzeguitarist/deck-plugins/releases/download/plugins%2F..%2F..%2Fa-1.zip",
        "https://github.com/yuzeguitarist/deck-plugins/releases/download//a-1.zip",
        "https://github.com/yuzeguitarist/deck-plugins/releases/download/",
        "https://github.com/yuzeguitarist/deck-plugins/archive/refs/heads/main.zip",
        "https://raw.githubusercontent.com/yuzeguitarist/deck-plugins/main/a.zip",
    ])
    func elsewhere(address: String) throws {
        #expect(!PluginStoreSource.isStore(try #require(URL(string: address))))
    }
}
