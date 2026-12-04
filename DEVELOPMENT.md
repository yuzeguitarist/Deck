# Developing Deck

Deck is a clipboard manager for macOS 14+. `Deck.xcodeproj` uses file-system
synchronized groups: new files under `Deck/` are part of the app target.

## Layout

Repository root: `Deck.xcodeproj`, `Config/` (Info.plist and build settings),
`Deck/` (app sources, below), `deckclip/` (the DeckClip command line tool, Rust),
`workers/` (Cloudflare Workers, each folder named after its Worker:
`deck-update-proxy` proxies update checks and downloads from GitHub Releases,
`diagnostics-ingest` stores diagnostics reports uploaded by the app in R2; deploy each
with `wrangler deploy` from its folder), `scripts/`, `photos/` and documentation.

| Folder under `Deck/` | Contents |
|---|---|
| `App/` | App delegate and menu bar entry point |
| `Core/` | UI-free logic shared with the unit tests: text detection and syntax scanning, Markdown and LaTeX rendering, fuzzy search, SQLite integrity checks, DeckClip signing, link cleanup, network policy |
| `Models/` | Clipboard items, tags, AI conversation models |
| `Services/` | Grouped by domain: `AI`, `CLI`, `Clipboard`, `Content`, `Context`, `Diagnostics`, `Migration`, `Plugins`, `Search`, `Security`, `Storage`, `Sync`, `Update` |
| `Controllers/`, `Views/` | AppKit window controllers and SwiftUI views |
| `Orbit/`, `Intents/` | Orbit ring launcher and App Intents |
| `Resources/`, `Assets.xcassets/` | Bundled resources and localization |
| `ThirdParty/` | `sqlite-vec` (vector search, NEON kernels on arm64) |
| `Tests/` | Headless unit tests (Swift Testing) |
| `Benchmarks/` | Standalone performance benchmarks with golden-output checks |
| `Tools/` | Maintenance scripts |
| `.release-protection/` | Release binary metadata scrubbing and audit |

## Build

Optional: copy `Config/Secrets.example.xcconfig` to `Config/Secrets.xcconfig` to
enable diagnostics uploads. Without it the app builds and runs with uploads off.

```sh
xcodebuild -project Deck.xcodeproj -scheme Deck -configuration Debug build
```

## Test

The `DeckTests` target compiles only `Deck/Core/` and `Deck/Tests/`; it never launches the
app or touches user data.

```sh
xcodebuild test -project Deck.xcodeproj -scheme Deck -destination 'platform=macOS'
```

Database and search behaviour is exercised headlessly by the Debug build's
memory-benchmark host, which uses an isolated store under the temporary directory
and creates no windows:

```sh
STORE="$(getconf DARWIN_USER_TEMP_DIR)deck-check"; mkdir -p "$STORE"
DECK_MEMOPT_STORAGE="$STORE" DECK_MEMOPT_SCENARIO=search-quality \
  path/to/Debug/Deck.app/Contents/MacOS/Deck
```

Scenarios that need no prepared data: `search-quality`, `paging`, `deferred-text`.
`build` prepares a dataset (`DECK_MEMOPT_FIXTURE=<dir>`) for `suite`,
`publication-race` and `hybrid-paging` (pass `-searchMode mixed`; copy the fixture
database into `$STORE/Deck/` first).

## Engineering checks

GitHub Actions runs the headless Xcode build and tests, Rust CI, offline Worker
contract tests, Lean proofs, bounded fuzzing and mutation testing on changes to
`main` and pull requests. The dependency advisory scan also runs daily, and
GitHub Dependency Review compares the dependency changes for each PR and push to
`main`.
First-time fork contributors may need a maintainer to approve the workflow.

| Area | Check |
|---|---|
| Swift and AppKit integration | Xcode 27.1 builds with Swift warnings treated as errors and publishes the test result and measured line coverage. The Debug integration tests use a fresh temporary database for each of `paging`, `deferred-text` and `search-quality`. Run `sh Deck/Benchmarks/AIProviders/run.sh` for offline provider integration. |
| Worker handlers | `node --test workers/*/*.test.mjs` with Node 24.12 or newer uses in-memory upstream, cache and R2 fixtures. |
| Formal verification | `cd verification && lean Invariants.lean` with Elan and the pinned Lean toolchain. See [the invariant inventory](verification/README.md) for proof assumptions, implementation links and counterexamples. |
| Dependency advisories | `bash scripts/dependency_audit.sh` with OSV-Scanner 2.7.1 checks tracked lockfiles and the vendored sqlite-vec upstream identity. |
| Workflow changes | `actionlint` with ShellCheck on the path checks Actions expressions, runner labels and shell syntax. |

### Fuzzing and test effectiveness

On macOS, install Homebrew `llvm@21` for the libFuzzer runtime. Run
`verification/swift-fuzz/run.sh /tmp/deck-swift-fuzz-results` to exercise the Swift
Markdown fence parser, streaming accumulator and binary float codec under
AddressSanitizer. Pass a saved input after the output directory to replay it.

From `deckclip/`, install cargo-fuzz 0.13.2 and Rust nightly-2026-06-17. Use the
tracked corpus and a fixed seed to reproduce the PR exercise. The daily and
manual robustness runs also explore with a longer time budget.

```sh
cargo +nightly-2026-06-17 fetch --locked --manifest-path fuzz/Cargo.toml
CARGO_NET_OFFLINE=true cargo +nightly-2026-06-17 fuzz run input_layout -- \
  -seed=12345 -runs=10000 -max_len=512 -timeout=5
```

The target compiles the application's terminal input layout source and checks
cursor and visual-cell mappings under AddressSanitizer. Keep a minimized,
non-sensitive input in the tracked corpus when a fuzz failure is confirmed.

With cargo-mutants 27.1.0, run the complete mutation campaign for that layout
module. CI fails if a viable mutation survives or if the baseline test fails.

```sh
cargo mutants --cargo-arg=--locked -p deckclip \
  -f 'deckclip/src/commands/chat/input_layout.rs' \
  -- --bin deckclip exhaustive_small_layouts_match_reference
```

## Tools

- `Deck/Tools/check_comment_only_changes.py`: proves an edit touched comments only
  (code tokens and string literals unchanged); `--han` lists non-English comments.
- `Deck/Tools/check_move_only.py`: proves a file split only moved code.
- `Deck/Tools/measure_footprint.sh`: samples the running app's memory footprint.
- `Deck/Benchmarks/Perf50/run-*.sh`: microbenchmarks; each checks its output against
  the previous implementation.
