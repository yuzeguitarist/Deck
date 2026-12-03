# Contributing to Deck

We welcome bug reports, feature discussions, documentation improvements, and
pull requests across the Deck repository. Contributions are covered by
the [Deck License](LICENSE.md) and the [Contributor License Agreement](CLA.md).
Please follow our [Code of Conduct](CODE_OF_CONDUCT.md) in all project spaces.

Use [GitHub Issues](https://github.com/yuzeguitarist/Deck/issues) for bugs and
feature requests. Include your Deck and macOS versions, and steps to reproduce
the problem when applicable. Use the private channel in our
[security policy](SECURITY.md) for security vulnerabilities.

## Opening a pull request

Keep the change focused, explain the problem and the fix, and describe what you
tested. Link any related issue. For AI-assisted changes, review and test every
change and name the tools you used in the description. See [AI_USAGE.md](AI_USAGE.md).

### Sign the Contributor License Agreement

Read the [Deck Contributor License Agreement](CLA.md). After you open your PR
against `main`, the CLA bot will post signing instructions. Using the account that
opened the PR, post this exact text as a standalone comment:

> I have read and agree to the Deck Contributor License Agreement.

The bot verifies the comment and updates the `CLA` status. Keep your signature
comment in the PR conversation as posted. You keep the copyright in your
contribution and grant the maintainer the licenses described in the agreement.

### Verify your changes

For macOS app changes, follow the build and headless test instructions in
[DEVELOPMENT.md](DEVELOPMENT.md). For DeckClip changes, run the Rust CI checks
locally from the `deckclip/` directory:

```bash
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked -- -D warnings
RUSTFLAGS='-D warnings' cargo build --workspace --all-targets --locked
cargo test --workspace --locked
```
