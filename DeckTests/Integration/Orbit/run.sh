#!/bin/sh
set -eu
project_root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd)
test_dir=$(mktemp -d "${TMPDIR:-/tmp}/deck-orbit-tests.XXXXXX")
trap 'rm -rf "$test_dir"' EXIT
cd "$project_root"

# Keep the bridge API file-private. Compile the test in the same source file.
cat Deck/Features/Orbit/OrbitCLIBridgeService.swift DeckTests/Integration/Orbit/MutationTests.swift > "$test_dir/Bridge.swift"
xcrun swiftc -swift-version 6 -default-isolation MainActor -warnings-as-errors -parse-as-library \
    Deck/Core/Orbit/OrbitRequestLifetime.swift "$test_dir/Bridge.swift" -o "$test_dir/bridge-tests"
"$test_dir/bridge-tests"
