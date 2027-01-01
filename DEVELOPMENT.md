# Developing Deck

Deck is a clipboard manager for macOS 14+. `Deck.xcodeproj` uses file-system
synchronized groups: a file added under `Deck/` is part of the app target.

| Folder | Contents |
|---|---|
| `Deck/` | The app. Everything in it ships in `Deck.app`. |
| `DeckTests/` | App tests. `Unit/` is the `DeckTests` target. `Integration/` runs app sources against stand-in providers and agents, and `deckclip` against the app. |
| `Config/` | Info.plist, build settings and bridging headers |
| `DeckSync/` | Swift package with the [sync engine](#sync) that all Decks share: documents, replica, encryption, iCloud, the local network and Bluetooth |
| `deckclip/` | DeckClip, the command line tool (Rust) |
| `workers/` | Cloudflare Workers, each folder named after its Worker: `deck-update-proxy` proxies update checks and downloads from GitHub Releases, `diagnostics-ingest` stores diagnostics reports uploaded by the app in R2. Deploy each with `wrangler deploy` from its folder. |
| `benchmarks/` | Performance benchmarks that check their output against known results |
| `verification/` | Lean proofs, fuzzing and mutation tests |
| `scripts/` | Repository checks, the choice of CI checks, maintenance scripts and [releasing](#releasing) |
| `releases/` | Release notes, one folder per version |
| `docs/`, `photos/` | User guide and README images |
| `press/` | [Press kit](press/README.md): icons, logos, screenshots and what they are rendered from |

## Source layout

Each source folder in `Deck/` is a layer. Code uses its own layer and the layers below
it. `UI/` and `Clipboard/` are on the same level and do not use each other.

| Folder in `Deck/` | Contents |
|---|---|
| `App/` | Entry point, app delegate, menu bar item and the headless checks of the Debug build |
| `Features/` | One folder per feature with its logic, views, settings page and preferences |
| `UI/` | Controls and layout constants that several features draw with |
| `Clipboard/` | The clipboard engine: items, pasteboard, search, storage and encryption |
| `Support/` | Preferences, keyboard events, caches, files, local network and links |
| `Core/` | Logic without UI or app state, also compiled into `DeckTests` |
| `Resources/` | Assets, strings and bundled files |
| `ThirdParty/` | Vendored sources, one folder per library |

| Folder in `Deck/Features/` | Feature |
|---|---|
| `AI/` | AI assistant: accounts, providers, agent sessions, conversations, chat window, tools and memory |
| `AppIntents/` | Actions for the Shortcuts app |
| `CLI/` | Local server for the `deckclip` command line tool |
| `CloudSync/` | Sync of the history and the tags through iCloud and with nearby devices |
| `ContextAware/` | History order by the app in front |
| `CursorAssistant/` | Suggestions at the text cursor |
| `Diagnostics/` | Optional diagnostics upload |
| `Feedback/` | Feedback dialog and survey card |
| `HotKeys/` | Global shortcuts, their recorder and settings page |
| `LANSharing/` | Sharing between Macs over Multipeer Connectivity and direct IP connections |
| `Links/` | Link metadata, previews and link cards |
| `Migration/` | Import from other clipboard managers |
| `OCR/` | Text recognition in images |
| `Orbit/` | Orbit installer and bridge |
| `Panel/` | The clipboard panel: window, top bar, history, cards, tags and search field |
| `PasteQueue/` | Queue mode and typing paste |
| `Permissions/` | The permission to control other apps, and the guide to it beside System Settings |
| `Plugins/` | JavaScript plugins: loading, running, checking and publishing |
| `Preview/` | Item previews: window, text, files, images and Figma |
| `QRCode/` | QR code of an item |
| `RemoteAI/` | Questions to the AI of this Mac from the person's other devices |
| `Settings/` | Settings window and the pages that belong to no feature |
| `SmartRules/` | Rules that act on new items |
| `SourceAnchors/` | The file and line an item was copied from |
| `Steganography/` | Hidden messages in images and text |
| `Templates/` | Template library |
| `Updates/` | Update checks and installation |
| `Welcome/` | First-launch guide |

### Rules

- Code lives in the feature it belongs to, and other features may use it. Code that
  belongs to no feature goes to the lowest layer that can hold it.
- Logic that needs neither UI nor app state goes to `Core/<subject>/`, with its tests in
  `DeckTests/Unit/<subject>/`.
- Folders are named after a subject, never after a kind of code such as `Views`,
  `Models`, `Services` or `Helpers`. A subject has the same name in every layer:
  `Core/AI` and `Features/AI`.
- A file has one main type and is named after it. Extensions that cover a topic are in
  `Type+Topic.swift`.
- A file has at most 1,000 lines and starts with the copyright line.
- A new feature is a new folder in `Deck/Features/` and a row in the table above.

`python3 scripts/check_layout.py` checks the rules. CI and the pre-commit hook run it.
Its `KNOWN_REFERENCES` are the remaining calls to a higher layer.

## Build

Optional: copy `Config/Secrets.example.xcconfig` to `Config/Secrets.xcconfig` to
enable diagnostics uploads. Without it the app builds and runs with uploads off.

```sh
xcodebuild -project Deck.xcodeproj -scheme Deck -configuration Debug build
```

### Sync

`DECK_ICLOUD=YES` signs the app with `Config/Deck-iCloud.entitlements`: the CloudKit container
`iCloud.app.deckclip.Deck`, which Deck for iPhone uses as well, notifications and a Keychain group. It
needs a provisioning profile of the team for these, which Xcode makes with `-allowProvisioningUpdates`:

```sh
xcodebuild -project Deck.xcodeproj -scheme Deck -configuration Debug DECK_ICLOUD=YES -allowProvisioningUpdates build
```

A build without the entitlements syncs only with nearby devices. Isolated runs do that over a network in
memory, `MemoryNetwork` of `DeckSync`, and use neither the network nor Bluetooth nor the Keychain.

| Part | Role |
|---|---|
| `SyncOutbox`, `SyncControl`, `SyncWaiting` | Tables of the history database. Triggers record every change in the outbox while sync is on. |
| `HistoryLink` | Keeps the history and the replica the same, in both directions |
| `Sync.sqlite` | The replica, beside the history. Encrypted with the key of the history in security mode. |
| `Received/` | Files of clips from other devices, beside the history in `Received/<clip>/<name>`, and pictures over 256 MB. The history keeps such a clip as the path of its file. The folder goes with its clip and moves with the storage folder. Plain files, also in security mode. |
| `Partials` | Downloads of originals in the caches of the app, until the history takes them |
| `CloudLink`, `NearbyLink`, `CloudRelay` | Connect the replica and the AI with other devices, in `DeckSync` |
| `DeviceSecrets` | The number, the identity and the keys of this Mac, in the login keychain under a name that belongs to the machine |

The clipboard holds what was copied last on any device. `HistoryLink` gives a clip that another device copied or
used to `ClipboardService.receive`, which puts it on the clipboard of this Mac alone, unless that changed later.

Only what a person deletes is deleted on other devices. Deletes that are upkeep of this Mac, such
as the retention period, pass `isUpkeep: true` or run in `DeckSQLManager.keepingToThisMac`.

Files of up to 2 GB that another device copied come to this Mac as files and paste as files, and so do
pictures over 256 MB. They leave it again for a third device. Files copied in Finder stay on this Mac,
apart from pictures, which other devices get as pictures.

## Test

The `DeckTests` target compiles only `Deck/Core/` and `DeckTests/Unit/`; it never launches
the app or touches user data.

```sh
xcodebuild test -project Deck.xcodeproj -scheme Deck -destination 'platform=macOS'
```

`DeckSync` has tests of its own, and `DeckSync/Spec/` has its protocols in TLA+. `check` runs the
model checker on them and needs Java.

```sh
swift test --package-path DeckSync
DeckSync/Spec/check
```

`DeckSync/Sources/DeckPQ/upstream/check` compares the C code of other projects with its manifest, and with
`--fetch` also with their repositories.

Database and search behaviour is exercised headlessly by the Debug build's
memory-benchmark host, which uses an isolated store under the temporary directory
and creates no windows:

```sh
STORE="$(getconf DARWIN_USER_TEMP_DIR)deck-check"; mkdir -p "$STORE"
DECK_MEMOPT_STORAGE="$STORE" DECK_MEMOPT_SCENARIO=search-quality \
  path/to/Debug/Deck.app/Contents/MacOS/Deck
```

Scenarios that need no prepared data: `search-quality`, `paging`, `important-first` (the list of the panel
against the history in the database, while clips are copied, marked, used and deleted; `DECK_MEMOPT_RUN=measure`
prints what its first page costs), `deferred-text`, `key-access`
and `key-access-later` (an encrypted history whose key the person refuses, allows or does not
answer for, and what follows once they do), `old-histories` (the history of every published
version, opened by this one).
`build` prepares a dataset (`DECK_MEMOPT_FIXTURE=<dir>`) for `suite`,
`publication-race` and `hybrid-paging` (pass `-searchMode mixed`; copy the fixture
database into `$STORE/Deck/` first).

Resource use is checked by `idle` (the process stops waking up once its windows are
closed), `resident` (memory, instructions and wake-ups while Deck waits in the menu
bar), `panel-load` (the cost of opening and scrolling the panel) and `renewal` (a
hand-over to a new process records what was copied in between). `panel-picture`
writes a picture of the panel for a scene file, and `history-strip` checks that every
card of the history strip keeps the state of its own item. A scenario that needs more
settings names them when they are missing.

`Info.plist` sets `MallocSpaceEfficient=1` for a copy that LaunchServices starts, which makes
the allocator give memory back as soon as it is free. A binary started directly has it only
with that variable in its environment, and memory is measured with it.

`settings` and `ai-chat` open the settings window and the chat window and fail when a
page, a menu or a state of the chat is wrong. They save files under the home folder, so
they need `CFFIXED_USER_HOME` set to an empty folder. With `DECK_MEMOPT_OUTPUT=<dir>` they
also write pictures. `CFFIXED_USER_HOME` does not move preferences: a Debug build with the app's bundle
identifier reads and writes the Mac's own Deck preferences, so a scenario that changes them puts them back
when it ends. `ai-chat` answers from a script instead of a model, keeps its window
behind the desktop and never takes the keyboard. `DECK_MEMOPT_PASTEBOARD=<name>` gives a Debug
build a clipboard of its own instead of the Mac's. `DECK_MEMOPT_RUN` picks a part of `ai-chat`:

| `DECK_MEMOPT_RUN` | What it does |
| --- | --- |
| `behavior` | Checks what the window does, with few pictures. |
| `look` | Takes a few pictures over light, white, grey and dark backgrounds. |
| `film` | Saves every frame of the window's animations. |
| `measure` | Prints what a long answer costs the main thread. |
| `try` | Opens the window in front, with sample chats, to be used by hand. The command-line agents of this Mac answer. |

`welcome` shows every step of the first-launch guide and the permission guide beside a stand-in for
System Settings, behind the desktop. `DECK_MEMOPT_RUN=try` opens the guide in front, `film` saves its
animations. It needs `CFFIXED_USER_HOME`.

`cursor-assistant` finds the insertion point of text fields behind the desktop, on every display, and
fails when it is not where AppKit draws it or when the list is not beside it.

`panel` selects, pastes, edits, deletes and drags items, recognizes the text of an image and pins the panel,
behind the desktop. It needs `CFFIXED_USER_HOME` and `DECK_MEMOPT_PASTEBOARD`.
`DECK_MEMOPT_RUN=dark` does it in the dark appearance, and `dragging` or `dragging-dark` only drags. `vertical` only
checks the bars of the vertical panel. `important-first` checks where the panel opens, its numbers, keys and marks with
few and many Important items, and `important-first-pictures` writes pictures of them into `DECK_MEMOPT_OUTPUT`. `image-text` or
`image-text-dark` only recognizes the text of images and selects it in the preview. `DECK_MEMOPT_RUN=soak` uses the panel for
a few minutes instead and fails when it keeps the processor busy or its memory grows.

`cloud-sync` connects the isolated history with a phone and an iCloud in memory, does what people do
on both sides, and fails when one side does not get it, when upkeep of the Mac reaches
the phone, or when doing a step twice makes a difference. Then a phone joins with a code and syncs directly,
without iCloud. It needs `DECK_MEMOPT_PASTEBOARD`, and on a Mac that has Deck a build with a
`PRODUCT_BUNDLE_IDENTIFIER` of its own.
`DECK_MEMOPT_RUN=measure` prints what a large history costs.

`remote-ai` asks the AI as an iPhone does, and fails when a request runs twice, late or without its
approval. It needs `CFFIXED_USER_HOME` and `DECK_MEMOPT_PASTEBOARD`.

`paste-queue` changes and clears the shortcut of a running queue and drags its capsule, behind the
desktop. It needs `CFFIXED_USER_HOME` and `DECK_MEMOPT_PASTEBOARD`, and reads what the capsule shows
through the accessibility interface of its own process. Then a pointer of its own goes from the rows to their
previews: everything in them can be read to its end, they stay on the way and close afterwards, take no keyboard,
stand beside the stack at every edge of every display, leave the preview of the panel alone, and keep what is only
in the memory out of the history. `DECK_MEMOPT_RUN=preview` checks only the previews, and each of `preview-contents`,
`preview-pointer`, `preview-windows`, `preview-edges` and `preview-copies` checks a part of that. `preview-times` prints how
long they take, and `preview-pictures` saves pictures of them.

`paste-queue-motion` measures the animations of the capsule on the display. With `DECK_MEMOPT_RUN=preview` the capsule
stays behind the desktop and grows while the pointer goes from one large preview to the next, and the scenario fails when
the main thread is busy for long.

### Diagnostics

Run the Debug app with a fresh store, home and pasteboard. This exercises the consent boundary,
capture, database, search, pasteboard write, warning aggregation and opt-out without sending a report.
The isolated Keychain simulates unavailable interaction, cancellation, retry and a later grant.
Use a build with its own bundle identifier if another Deck is running.

```sh
ROOT="$(mktemp -d "$(getconf DARWIN_USER_TEMP_DIR)deck-diag.XXXXXXXX")"
mkdir -p "$ROOT/store" "$ROOT/home"
CFFIXED_USER_HOME="$ROOT/home" HOME="$ROOT/home" DECK_MEMOPT_STORAGE="$ROOT/store" \
  DECK_MEMOPT_PASTEBOARD="deck.test.$(uuidgen)" DECK_MEMOPT_SCENARIO=diagnostics \
  path/to/Debug/Deck.app/Contents/MacOS/Deck
node workers/diagnostics-ingest/summary.mjs --by-access "$ROOT/store/report.json" "$ROOT/store/access-report.json"
node --test workers/diagnostics-ingest/*.test.mjs
```

Deploy the Worker supporting `POST /v2/report` before distributing a configured app. The Worker
requires `UPLOAD_TOKEN`. Only the operator's analysis environment needs the separate `READ_TOKEN`
as `DECK_DIAGNOSTICS_READ_TOKEN`. Run `node workers/diagnostics-ingest/summary.mjs --remote`
to read all retained v2 reports without saving local copies. Alternatively pass local report files or
JSON copied from Preview. Use only the latest snapshot of a given report. Identical copies count
once and conflicting snapshots are rejected. Results are grouped by version and build. Add `--by-day` or `--by-system` to split
by reporting day or by macOS version and process architecture. No identifiers appear in the output.

For a support request with a voluntarily provided installation ID, set `DECK_DIAGNOSTICS_CLIENT_ID`
locally and add `--client`. The ID is checked before reading reports and filters results locally.
Turning sharing off and on replaces the ID. Earlier reports require the ID used at that time.

```sh
node workers/diagnostics-ingest/summary.mjs --remote --client --by-day --by-access
```

- `--by-access` splits by effective Accessibility access, the macOS Input Monitoring preflight and
  the history encryption setting. Observations happen at startup, app activation changes, changes to
  security mode and daily rollover. An installation can contribute to multiple groups. `inputTap`
  measures real attempts to start a key event tap, which can disagree with a cached preflight.
- `historyKeyAccess` measures preparation of a protected history, including cache hits. A suppressed
  retry makes no new request. The metadata, local item, original item, creation and save operations
  show actual Keychain results. A missing optional item is an empty result. Only
  `errSecInvalidKeychain` produces `keychainInvalid`. An item decoding failure or an unreadable history
  cannot establish Keychain corruption. An absent observation says nothing about the Keychain.
- `historySchema.marksUpdated` counts successful openings where SQLite updated history encryption
  flags. It says nothing about the number or contents of rows, or whether the values could be opened.
- Compare `failedInstallations` with `installations` for each operation. IDs represent opt-ins and
  change on re-enabling. They cannot establish daily active users. A report's day ends at 15:00 local
  time. Offline uploads can arrive later. Retries reuse one immutable report ID.
- `failureRate` excludes cancellations from the denominator. Empty results count as completed. A
  blocked paste counts as a failure with a reason. Dispatching a shortcut cannot confirm that a
  destination accepted it. Successful and empty durations are pooled before calculating percentiles.
  Each result is an upper bound in milliseconds, rounded up to a power of two.
- `sessions` counts runs participating in a period, including a process spanning the boundary.
  `interruptedRuns` indicates a missing clean exit, including a force quit. Activity is checkpointed
  after 60 seconds and flushed on normal exit. An interruption can lose recent changes.
- Memory is the highest observed footprint per report. CPU time and interrupt wakeups are normalized
  by awake time. CPU usage may exceed 100% across cores. Sampling follows activity, pressure, app
  activation and report boundaries. No sampler wakes an idle app every minute.

## Engineering checks

`.github/workflows/ci.yml` runs the checks below on pull requests and on `main`.
`scripts/ci/checks.py` lists the inputs of each check, and computes a deterministic content key
from those inputs and each check's workflow definition. A job checks out the inputs of its check
and nothing else, so a check that starts to read another file fails until that file is one of its
inputs. A new file has to be an input of a check or listed in `UNUSED`.

The PR time budget is under ten minutes from trigger to the last required check, including queue
time and CodeQL. Aim for under three minutes. A timeout, cancellation or incomplete scan does
not count as a pass.

- For known feature inputs, PRs run the union of affected scenarios in `scripts/ci/checks.py`.
  Shared or unclassified app inputs retain all integration scenarios. A partial pass has a separate
  key and cannot certify a full run on `main` or a release.
- The app and unit tests restore separate Xcode compiler caches. Swift CodeQL always builds from
  source on a cache miss for the analysis and verifies that the production Swift files were extracted.
- Checks whose content key already passed in a recent trusted workflow run are reused without
  re-running.
- On pull requests, checks whose content key matches an active in-flight job on the same PR are
  adopted instead of being cancelled and restarted, while obsolete PR runs and replaced jobs are
  cancelled immediately.
- `codeql.yml` (`scripts/ci/codeql_plan.py`) analyzes only languages whose inputs changed and
  reuses or adopts unchanged language analyses on pull requests.
- The summary of a run lists whether each check ran, was reused, or was adopted in-flight.
- **Actions › CI › Run workflow** runs every check, or one of them, on any branch. So does
  `gh workflow run ci.yml --ref <branch> -f check=all`.
- Every check runs once a day on `main`.
- `All needed checks passed` fails unless every chosen check passed (locally, reused, or adopted).

First-time fork contributors may need a maintainer to approve the workflow.

| Area | Check |
|---|---|
| Swift and AppKit integration | Xcode 27.1 builds with Swift warnings treated as errors and publishes the test result and measured line coverage. The Debug integration tests use a fresh temporary database for each of `paging`, `deferred-text` and `search-quality`, check settings pages, chat window states, `cloud-sync` and `remote-ai`. Run `sh DeckTests/Integration/AIProviders/run.sh` and `sh DeckTests/Integration/Agents/run.sh` for offline provider and agent session integration. |
| Sync engine | `swift test --package-path DeckSync` |
| Sync with published iPhone apps | `DeckSync/Interop/check` syncs this checkout with the engine of every release in `DeckSync/Interop/releases`. |
| Sync protocols | `DeckSync/Spec/check` runs the TLA+ model checker, which needs Java, in parallel shards on Linux. A configuration named `*-bug-*` holds a deliberate mistake and has to fail. |
| Cryptography of other projects | `DeckSync/Sources/DeckPQ/upstream/check --fetch` compares the vendored C code with its manifest and with the named commits of its repositories. |
| `deckclip` and the app | `sh DeckTests/Integration/CLI/run.sh path/to/Debug/Deck.app` starts the app with its own home folder, a few clips and a stand-in for a local AI server, and runs `deckclip` against it. The test that uses the clipboard runs when `CI` is set. |
| Choice of checks | `python3 -m unittest discover -s scripts/ci` tries every combination of changed files, verifies content-key reuse and cancellation logic, and compares the jobs with the inputs. |
| Source layout | `python3 scripts/check_layout.py` checks folders, file names, sizes, layers, and settings source rules on Linux. |
| Release notes and scripts | `python3 scripts/release/notes.py check` and `python3 -m unittest discover -s scripts/release` |
| Worker handlers | `node --test workers/*/*.test.mjs` with Node 24.12 or newer uses in-memory upstream, cache and R2 fixtures. |
| Formal verification | `cd verification && lean Invariants.lean` with Elan and the pinned Lean toolchain. See [the invariant inventory](verification/README.md) for proof assumptions, implementation links and counterexamples. |
| Dependency advisories | `bash scripts/dependency_audit.sh` with OSV-Scanner 2.7.1 checks tracked lockfiles and the vendored sqlite-vec upstream identity. |
| Workflow changes | `actionlint` with ShellCheck on the path checks Actions expressions, runner labels and shell syntax. |

### Fuzzing and test effectiveness

In CI, `swift-fuzz` runs natively on Linux (`ubuntu-latest`) using `swiftc -sanitize=fuzzer,address`.
On macOS, install Homebrew `llvm@21` for the libFuzzer runtime. Run
`verification/swift-fuzz/run.sh /tmp/deck-swift-fuzz-results` to exercise the Swift
Markdown fence parser, the Markdown stream of the chat and the binary float codec under
AddressSanitizer. Pass a saved input after the output directory to replay it.

From `deckclip/`, install cargo-fuzz 0.13.2 and Rust nightly-2026-06-17. Use the
tracked corpus and a fixed seed to reproduce the PR exercise. The nightly and
manual runs also explore with a longer time budget.

```sh
cargo +nightly-2026-06-17 fetch --locked --manifest-path fuzz/Cargo.toml
CARGO_NET_OFFLINE=true cargo +nightly-2026-06-17 fuzz run input_layout -- \
  -seed=12345 -runs=10000 -max_len=512 -timeout=5
```

The target compiles the application's terminal input layout source and checks
cursor and visual-cell mappings under AddressSanitizer. Keep a minimized,
non-sensitive input in the tracked corpus when a fuzz failure is confirmed.

With cargo-mutants 27.1.0, run the complete mutation campaign for that layout
module from the root of the repository. CI fails if a viable mutation survives or if the baseline test fails.

```sh
verification/mutants.sh /tmp/deck-mutants -j 4
```

## Releasing

The version is `MARKETING_VERSION` of the Deck target. Its notes are
`releases/<version>/en.md` and `zh-cn.md`: the name of the release, then sections of
points, the same ones in both languages.

1. `python3 scripts/release/start.py <version>` begins a version: it sets the number and
   creates empty notes. A change that users notice adds its point to both files.
2. `python3 scripts/release/notes.py changelog` writes the finished notes into
   `CHANGELOG.md` and `CHANGELOG_CN.md`. The website shows them once the version is published.
3. **Actions › Release › Run workflow** on `main` publishes it.

| Job | What it does |
|---|---|
| Check that the version is ready | The notes are complete and in the changelogs, the version is new, and every check of the commit passed. |
| Build, sign and notarize | `scripts/release/package.sh` makes `Deck.dmg`, with the secrets of the environment `release`. |
| Publish | Creates the GitHub release from the notes, with the image, checksums and the encrypted debug symbols. |
| Announce | Advances `docs-live` and the wiki to the tag, then waits until updates in the app and the website have the release. `announce-release.yml` can run again for a tag. |

With **Publish** switched off, the workflow only makes the image and keeps it with the run.
`gh attestation verify Deck.dmg --repo yuzeguitarist/Deck` names the run that an image comes from.

- `scripts/release/setup.sh` creates the environment and stores its secrets. The owner runs
  it once.
- `SIGN_IDENTITY=- scripts/release/package.sh` makes an image for this Mac, without a
  certificate and without notarization. It needs Python 3.11 or newer and Rust.
- `scripts/release/symbols.sh <version>` fetches the debug symbols of a release.
- `scripts/release/dmg/` describes the window of the disk image. `render.swift` draws its
  background with CueFlip Serif, which is not part of this repository, and is needed only
  when the picture changes.

## Tools

- `scripts/check_layout.py`: checks the source layout rules above.
- `scripts/build_wiki.py`: writes the English user guide as wiki pages from `docs-live`. `docs.yml`
  and `announce-release.yml` run it whenever the live guide changes.
- `scripts/docs_publish.py`: decides whether `docs/guide/` changes on `main` publish immediately
  to `docs-live` or wait for the next release, and advances `docs-live` on release.
- `scripts/check_move_only.py`: proves a file split only moved code.
- `scripts/check_comment_only_changes.py`: proves an edit touched comments only
  (code tokens and string literals unchanged); `--han` lists non-English comments.
- `scripts/press-kit/render.swift`: renders the [press kit](press/README.md) and the README
  pictures from the app.
- `scripts/measure_footprint.sh`: samples the running app's memory footprint.
- `benchmarks/micro/run-*.sh`: microbenchmarks; each checks its output against the
  previous implementation.
