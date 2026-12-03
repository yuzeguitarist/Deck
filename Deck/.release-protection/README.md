# Release binary protection

Scrubs Swift metadata from Release builds and audits the final app bundle. It runs
with the macOS system Python 3, the Apple command line tools and this source tree.

## Installing into the project

`Deck.xcodeproj` and `release.sh` live one level above this repository. This folder
versions the tools together with two patches that hook them into those files. From
the repository root:

```sh
/usr/bin/python3 -B .release-protection/install.py --check
/usr/bin/python3 -B .release-protection/install.py
```

The installer works on the parent directory by default (`--project-root` selects
another). It validates every patch on a temporary copy before replacing files,
recognises patches that are already applied, and refuses to overwrite files that
changed incompatibly. The project patch also keeps `.release-protection` out of the
app's resources.

## Where it runs

- Xcode, Deck target, Release only: the `Protect Release Metadata` phase runs after
  linking. It scrubs, simulates the final strip on a copy and audits it; Xcode then
  generates the dSYM, strips and signs.
- `release.sh`: after export it scrubs and strips again, injects `deckclip`, audits
  the whole app and re-signs. Repack and resume modes go through the same audit.
- Debug builds are never scrubbed, and `release.sh` refuses Debug builds.

## What it does

- Release uses `-O` without debug dylib, previews, testability or serialized debug
  options; full strip, no exported app symbols, no function-starts table.
- Finds Deck's type descriptors through Swift ABI relative pointers (including
  descriptors missing from the registry) and rewrites type names, private
  reflection labels, exclusive ivar labels, diagnostic type names and Swift file
  names with same-length names derived from each architecture's Mach-O UUID.
  Offsets, layout, field counts and non-empty labels are preserved.
- Audits every uncompressed nested Mach-O and rejects Swift AST, DWARF, LLVM data
  and build artifacts. The main binary must also have no remaining scrubbable
  metadata, Swift definition symbols, exported names or function-starts table.

## What is kept on purpose

- `SWIFT_REFLECTION_METADATA_LEVEL=all`: SwiftUI and Combine need reflection
  structure and non-empty names.
- App Intents type and field names, so `Metadata.appintents` resolves them.
- Objective-C class names, selectors, shared ivar strings, CodingKeys, business
  data and third-party runtime type names.
- The embedded `OrbitApp.zip` is left untouched.

Swift metadata sections still exist; this does not remove all Swift information or
encrypt strings.

## Verifying locally

```sh
/usr/bin/python3 -B -m unittest discover -s .release-protection/scripts -p test_macho_swift_scrub.py -v
/usr/bin/python3 -B .release-protection/scripts/macho_swift_scrub.py /path/to/Deck.app --audit-app --report /path/to/audit.json
codesign --verify --deep --strict /path/to/Deck.app
```

The tests cover native arm64 runs before and after scrubbing, Codable keys and
persisted data, Combine publishing, SwiftUI layout, actors, generics, KeyPaths, App
Intents name resolution, Objective-C/KVC, universal binary merge and split,
repeated scrubbing, corrupt input rejection, shared ivar and selector exclusions and
skipping Debug builds. Type names are cross-checked with an independent string scan.
