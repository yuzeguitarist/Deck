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

## Tools

- `Deck/Tools/check_comment_only_changes.py`: proves an edit touched comments only
  (code tokens and string literals unchanged); `--han` lists non-English comments.
- `Deck/Tools/check_move_only.py`: proves a file split only moved code.
- `Deck/Tools/measure_footprint.sh`: samples the running app's memory footprint.
- `Deck/Benchmarks/Perf50/run-*.sh`: microbenchmarks; each checks its output against
  the previous implementation.
