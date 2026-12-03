#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/deck-exact-ascii-bench"
swiftc -O -framework AppKit -o "$OUT" \
  "$ROOT/Core/Search/FuseSearch.swift" \
  "$ROOT/Services/Search/SearchService.swift" \
  "$ROOT/Benchmarks/Perf50/ExactAsciiBench.swift"
exec "$OUT" "$@"
