#!/usr/bin/env bash
# Changes the layout of the composer's text in every way cargo-mutants knows and fails if its tests miss one:
# mutants.sh OUTPUT_DIR [cargo-mutants options]
# The layout and its tests use nothing else of deckclip, so they are built as a crate of their own.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$1"
output="$(cd "$1" && pwd)"
shift

crate="$(mktemp -d "${TMPDIR:-/tmp}/deck-mutants.XXXXXX")"
trap 'rm -rf "$crate"' EXIT
mkdir "$crate/src"
cp "$root"/deckclip/deckclip/src/commands/chat/input_layout{,_tests}.rs "$crate/src"
printf 'mod input_layout;\n#[cfg(test)]\nmod input_layout_tests;\n' > "$crate/src/lib.rs"
{
    printf '[package]\nname = "input-layout"\nversion = "0.0.0"\nedition = "2021"\n\n[dependencies]\n'
    grep -E '^unicode-(segmentation|width) = ' "$root/deckclip/deckclip/Cargo.toml"
} > "$crate/Cargo.toml"
# deckclip's versions of the dependencies.
cp "$root/deckclip/Cargo.lock" "$crate"
cd "$crate"
cargo +stable fetch --quiet

cargo +stable mutants --list --file src/input_layout.rs > "$output/selected"
test -s "$output/selected"
cargo +stable mutants --cargo-arg=--locked --file src/input_layout.rs --output "$output" "$@" \
    -- --lib exhaustive_small_layouts_match_reference
