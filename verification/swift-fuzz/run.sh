#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
    echo "Usage: $0 OUTPUT_DIR [CRASH_INPUT or libFuzzer options]" >&2
    exit 2
fi

root="$(cd "$(dirname "$0")/../.." && pwd)"
mkdir -p "$1"
output="$(cd "$1" && pwd)"
shift

work="$(mktemp -d "${TMPDIR:-/tmp}/deck-swift-fuzz.XXXXXX")"
trap 'rm -rf "$work"' EXIT

sources=(
    "$root/verification/swift-fuzz/FuzzDeckCore.swift"
    "$root/Deck/Core/Text/MarkdownCodeFence.swift"
    "$root"/Deck/Core/Text/LaTeX*.swift
    "$root/Deck/Core/Text/MarkdownBlock.swift"
    "$root/Deck/Core/Text/MarkdownLine.swift"
    "$root/Deck/Core/Text/MarkdownStream.swift"
    "$root/Deck/Core/Text/MarkdownTableRow.swift"
    "$root/Deck/Core/Support/Float32LittleEndian.swift"
)

if [[ "$(uname -s)" == Linux ]]; then
    swiftc -parse-as-library -O -g -sanitize=fuzzer,address \
        "${sources[@]}" \
        -o "$work/fuzz-deck-core"
    # Match Darwin ASan defaults: Foundation/ICU one-time caches on Linux are intentionally never freed.
    export ASAN_OPTIONS="${ASAN_OPTIONS:+$ASAN_OPTIONS:}detect_leaks=0"
    if symbolizer="$(command -v llvm-symbolizer 2>/dev/null)"; then
        export ASAN_SYMBOLIZER_PATH="$symbolizer"
    fi
else
    llvm="$(brew --prefix llvm@21)"
    if [[ ! -x "$llvm/bin/clang" ]]; then
        echo "Swift fuzzing on macOS requires Homebrew llvm@21 (brew install llvm@21)." >&2
        exit 1
    fi
    runtime="$("$llvm/bin/clang" -print-resource-dir)/lib/darwin/libclang_rt.fuzzer_osx.a"

    # Swift's Darwin driver supports sanitizer edge coverage but does not link libFuzzer.
    xcrun swiftc -parse-as-library -O -g -sanitize=address \
        -sanitize-coverage=edge,inline-8bit-counters,pc-table \
        "${sources[@]}" \
        -Xlinker "$runtime" -Xlinker -lc++ -o "$work/fuzz-deck-core"
    export ASAN_SYMBOLIZER_PATH="$llvm/bin/llvm-symbolizer"
fi
if [[ $# -gt 0 && -f "$1" ]]; then
    "$work/fuzz-deck-core" "$@"
    exit
fi

mkdir "$work/corpus"
# shellcheck disable=SC2016
{
    printf '\000```` swift\n````` \t' > "$work/corpus/backtick-fence"
    printf '\000~~~ literal `code`\n~~~' > "$work/corpus/tilde-fence"
    printf '\001# One\n\n- a\n  - b\000\r\000\n1. c\n\n> d\000\n```swift\nlet e\000 = 1\n```\n👩‍💻' > "$work/corpus/stream-blocks"
    printf '\001| a | b |\n| --\000- | :-: |\n| `|` | \\| |\n\n$$\nx\n$$' > "$work/corpus/stream-table"
}
printf '\002\000\000\000\200\322\004\300\177' > "$work/corpus/float-bits"

"$work/fuzz-deck-core" "$work/corpus" -artifact_prefix="$output/" \
    -seed=20261204 -runs=25000 -max_len=4096 -timeout=5 "$@"
