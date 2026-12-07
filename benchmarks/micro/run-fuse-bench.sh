#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/deck-fuse-search-bench"
swiftc -O -framework AppKit \
  -o "$OUT" \
  "$ROOT/Deck/Core/Search/FuseSearch.swift" \
  "$ROOT/benchmarks/micro/FuseSearchBench.swift"
exec "$OUT" "$@"
