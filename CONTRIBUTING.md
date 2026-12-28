# Contributing to Deck

We welcome bug reports, feature discussions, documentation improvements, and
pull requests across the Deck repository. You contribute under the
[Contributor License Agreement](legal/CLA.md). The repository itself is licensed under the
[Deck License](LICENSE.md).
Please follow our [Code of Conduct](CODE_OF_CONDUCT.md) in all project spaces.

Use [GitHub Issues](https://github.com/yuzeguitarist/Deck/issues) for bugs and
feature requests. Include your Deck and macOS versions, and steps to reproduce
the problem when applicable. Use the private channel in our
[security policy](SECURITY.md) for security vulnerabilities.

## Opening a pull request

Keep the change focused, explain the problem and the fix, and describe what you
tested. Link any related issue. For AI-assisted changes, review and test every
change and name the tools you used in the description. See the
[AI Usage Policy](legal/AI_USAGE.md).

### Sign the Contributor License Agreement

Read the [Deck Contributor License Agreement](legal/CLA.md). After you open your PR
against `main`, the CLA bot will post signing instructions. Everyone who wrote the PR
signs: the person who opened it and every author and co-author of its commits. Each
posts this exact text as a standalone comment from their own account:

> I have read and agree to the Deck Contributor License Agreement.

The bot verifies the comments and updates the `CLA` status. Nobody can merge the PR
before it passes. Keep your signature comment in the PR conversation as posted: an
edited comment does not count. The bot finds the accounts of commit authors by email
address, so commit with an address that belongs to your GitHub account. You keep the
copyright in your contribution and grant the maintainer the licenses described in the
agreement.

### Changes to legal documents

Pull requests that change protected legal documents require approval from the
repository owner. The bot posts the exact confirmation sentence for the current
PR revision. The owner posts it as a new comment on GitHub and can merge manually
once the `Legal document approval` check passes. AI assistants should relay the
approval request to the owner.

### Verify your changes

Install the local Git hygiene hook once per clone. Run the following from the
repository root if you use Homebrew on macOS.

```bash
brew install gitleaks trufflehog
git config --local core.hooksPath .githooks
```

The hook requires Python 3. It checks the
[source layout](DEVELOPMENT.md#source-layout) and scans staged Git blobs for
credentials, personal details (home folder paths, personal email addresses,
metadata in `press/` pictures), prohibited files and files over 10 MiB. GitHub
Actions also checks the resulting tree and every incoming commit. If a check fails, remove
the reported file from the index or replace the credential with a reference
to local configuration or a GitHub Actions secret. Stage the correction and
retry. Keep shared environment templates limited to placeholder values. To
scan a full checkout, run `python3 scripts/check_git_hygiene.py --snapshot HEAD`.

If a real credential reached GitHub, revoke or rotate it at the provider
immediately and contact the maintainer privately using [SECURITY.md](SECURITY.md).
Deleting the file in a later commit leaves the old value in Git history.

For macOS app changes, follow the source layout, build and headless test
instructions in [DEVELOPMENT.md](DEVELOPMENT.md). For DeckClip changes, run the
Rust checks of CI locally from the `deckclip/` directory:

```bash
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked -- -D warnings
RUSTFLAGS='-D warnings' cargo build --workspace --all-targets --locked
cargo test --workspace --locked
```
