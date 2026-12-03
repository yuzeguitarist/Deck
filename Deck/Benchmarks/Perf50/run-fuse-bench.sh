#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/deck-fuse-search-bench"
swiftc -O -framework AppKit \
  -o "$OUT" \
  "$ROOT/Core/Search/FuseSearch.swift" \
  "$ROOT/Benchmarks/Perf50/FuseSearchBench.swift"
exec "$OUT" "$@"
