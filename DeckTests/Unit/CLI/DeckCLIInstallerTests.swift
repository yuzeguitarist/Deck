import Foundation
import Testing

/// Adding the deckclip directory to PATH must only ever append one exact line to an
/// existing zsh startup file, and never touch anything else.
@Suite("CLI installer shell setup")
struct DeckCLIInstallerTests {
    private let managedLine = "export PATH=\"/tmp/deck-bin:$PATH\"  # Added by Deck.app"
    private let zshPath = "/bin/zsh"
    private let cleanEnvironment = ["PATH": "/usr/bin:/bin"]

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("deck-cli-installer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func write(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func install(home: URL, shell: String? = nil, environment: [String: String]? = nil) -> DeckCLIInstaller.ShellRCUpdateResult {
        DeckCLIInstaller.ensurePathInShellRC(
            "/tmp/deck-bin",
            homeDirectoryURL: home,
            shellPath: shell ?? zshPath,
            environment: environment ?? cleanEnvironment
        )
    }

    @Test("The PATH line is appended to an existing .zshrc")
    func appendsToZshrc() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let zshrc = home.appendingPathComponent(".zshrc")
        try write("alias ll='ls -l'\n", to: zshrc)

        #expect(install(home: home) == .appended(zshrc))
        #expect(try String(contentsOf: zshrc, encoding: .utf8) == "alias ll='ls -l'\n\(managedLine)\n")
    }

    @Test("A file without a trailing newline does not get its last line glued to ours")
    func addsLeadingNewline() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let zshrc = home.appendingPathComponent(".zshrc")
        try write("alias a=b", to: zshrc)

        #expect(install(home: home) == .appended(zshrc))
        #expect(try String(contentsOf: zshrc, encoding: .utf8) == "alias a=b\n\(managedLine)\n")
    }

    @Test("Running twice does not duplicate the line")
    func idempotent() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let zshrc = home.appendingPathComponent(".zshrc")
        try write("# rc\n", to: zshrc)

        #expect(install(home: home) == .appended(zshrc))
        let afterFirst = try String(contentsOf: zshrc, encoding: .utf8)
        #expect(install(home: home) == .alreadyPresent(zshrc))
        #expect(try String(contentsOf: zshrc, encoding: .utf8) == afterFirst)
    }

    @Test("A file in another encoding keeps every byte and gets the line once")
    func otherEncoding() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let zshrc = home.appendingPathComponent(".zshrc")
        let original = Data([0x23, 0x20, 0xD6, 0xD0, 0xCE, 0xC4, 0x0A])
        try original.write(to: zshrc)

        #expect(install(home: home) == .appended(zshrc))
        #expect(install(home: home) == .alreadyPresent(zshrc))
        #expect(try Data(contentsOf: zshrc) == original + Data("\(managedLine)\n".utf8))
    }

    @Test("A .zshrc that links to another file stays a link, and that file keeps its content")
    func linkedZshrc() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let dotfile = home.appendingPathComponent("dotfiles-zshrc")
        try write("alias a=b\n", to: dotfile)
        let zshrc = home.appendingPathComponent(".zshrc")
        try FileManager.default.createSymbolicLink(at: zshrc, withDestinationURL: dotfile)

        #expect(install(home: home) == .appended(zshrc))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: zshrc.path) == dotfile.path)
        #expect(try String(contentsOf: dotfile, encoding: .utf8) == "alias a=b\n\(managedLine)\n")
    }

    @Test("An existing line in .zprofile counts as already configured")
    func alreadyPresentInZprofile() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let zprofile = home.appendingPathComponent(".zprofile")
        let original = "eval \"$(/opt/homebrew/bin/brew shellenv)\"\n\(managedLine)"
        try write(original, to: zprofile)
        try write("# rc\n", to: home.appendingPathComponent(".zshrc"))

        #expect(install(home: home) == .alreadyPresent(zprofile))
        #expect(try String(contentsOf: zprofile, encoding: .utf8) == original)
    }

    @Test("Lines that merely mention the directory are not mistaken for the managed line")
    func substringMatchesDoNotCount() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let zshrc = home.appendingPathComponent(".zshrc")
        try write("export MANPATH=\"/tmp/deck-bin:$MANPATH\"\nalias note='echo /tmp/deck-bin'\n", to: zshrc)

        #expect(install(home: home) == .appended(zshrc))
        let content = try String(contentsOf: zshrc, encoding: .utf8)
        #expect(content.contains("export MANPATH=\"/tmp/deck-bin:$MANPATH\""))
        #expect(content.components(separatedBy: managedLine).count == 2)
    }

    @Test("A ZDOTDIR set in .zshenv redirects the edit and leaves the home files alone")
    func honorsZdotdirFromZshenv() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let zdotdir = home.appendingPathComponent(".config/zsh", isDirectory: true)
        try FileManager.default.createDirectory(at: zdotdir, withIntermediateDirectories: true)
        try write("export ZDOTDIR=\"$HOME/.config/zsh\"\n", to: home.appendingPathComponent(".zshenv"))
        let zprofile = zdotdir.appendingPathComponent(".zprofile")
        try write("# profile\n", to: zprofile)

        #expect(install(home: home) == .appended(zprofile))
        #expect(try String(contentsOf: zprofile, encoding: .utf8).contains(managedLine))
        #expect(!exists(home.appendingPathComponent(".zshrc")))
        #expect(!exists(home.appendingPathComponent(".zprofile")))
    }

    @Test("ZDOTDIR from the environment takes priority")
    func honorsEnvironmentZdotdir() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let envDir = home.appendingPathComponent("env-zdotdir", isDirectory: true)
        try FileManager.default.createDirectory(at: envDir, withIntermediateDirectories: true)
        let envZprofile = envDir.appendingPathComponent(".zprofile")
        try write("# env\n", to: envZprofile)
        let homeZprofile = home.appendingPathComponent(".zprofile")
        try write("# home\n", to: homeZprofile)

        let result = install(home: home, environment: cleanEnvironment.merging(["ZDOTDIR": envDir.path]) { $1 })
        #expect(result == .appended(envZprofile))
        #expect(!(try String(contentsOf: homeZprofile, encoding: .utf8).contains(managedLine)))
    }

    @Test("Missing startup files are never created")
    func doesNotCreateFiles() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }

        #expect(install(home: home) == .skipped)
        #expect(!exists(home.appendingPathComponent(".zshrc")))
        #expect(!exists(home.appendingPathComponent(".zprofile")))
    }

    @Test("A read-only .zshrc falls back to .zprofile")
    func readOnlyZshrcFallsBack() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let zshrc = home.appendingPathComponent(".zshrc")
        let zprofile = home.appendingPathComponent(".zprofile")
        try write("# rc\n", to: zshrc)
        try write("# profile\n", to: zprofile)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: zshrc.path)

        #expect(install(home: home) == .appended(zprofile))
        #expect(try String(contentsOf: zshrc, encoding: .utf8) == "# rc\n")
    }

    @Test("Nothing is written when every startup file is read-only")
    func allReadOnlySkips() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        for name in [".zshrc", ".zprofile"] {
            let url = home.appendingPathComponent(name)
            try write("# \(name)\n", to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        }

        #expect(install(home: home) == .skipped)
        #expect(try String(contentsOf: home.appendingPathComponent(".zshrc"), encoding: .utf8) == "# .zshrc\n")
    }

    @Test("Other shells and unusable shell paths are skipped without touching files", arguments: [
        "/bin/bash", "/usr/bin/fish", "/nonexistent/zsh",
    ])
    func skipsNonZsh(shell: String) throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let zshrc = home.appendingPathComponent(".zshrc")
        try write("# rc\n", to: zshrc)

        #expect(install(home: home, shell: shell) == .skipped)
        #expect(try String(contentsOf: zshrc, encoding: .utf8) == "# rc\n")
    }

    @Test("Verbose .zshenv output exceeding the pipe buffer does not deadlock ZDOTDIR resolution")
    func verboseZshenvDoesNotDeadlock() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let zdotdir = home.appendingPathComponent(".config/zsh-noisy", isDirectory: true)
        try FileManager.default.createDirectory(at: zdotdir, withIntermediateDirectories: true)
        // Emit >128 KB to both stdout and stderr before setting ZDOTDIR.
        let noisyZshenv = """
        repeat 2000; do printf '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\\n'; done
        repeat 2000; do printf 'stderr-secret-token-0123456789abcdef0123456789abcdef0123456789abcdef\\n' >&2; done
        export ZDOTDIR="$HOME/.config/zsh-noisy"
        """
        try write(noisyZshenv, to: home.appendingPathComponent(".zshenv"))
        let zshrc = zdotdir.appendingPathComponent(".zshrc")
        try write("# noisy\n", to: zshrc)

        #expect(install(home: home) == .appended(zshrc))
        #expect(try String(contentsOf: zshrc, encoding: .utf8).contains(managedLine))
    }
}
