#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/deck-exact-ascii-bench"
swiftc -O -framework AppKit -o "$OUT" \
  "$ROOT/Deck/Core/Search/FuseSearch.swift" \
  "$ROOT/Deck/Core/Search/SearchAppAliases.swift" \
  "$ROOT/Deck/Core/Search/SearchQuery.swift" \
  "$ROOT/Deck/Core/Search/SearchQueryMatcher.swift" \
  "$ROOT/Deck/Core/Search/SearchQueryMatcher+UTF8Folded.swift" \
  "$ROOT/Deck/Clipboard/Search/SearchMode.swift" \
  "$ROOT/Deck/Clipboard/Search/SearchService.swift" \
  "$ROOT/benchmarks/micro/ExactAsciiBench.swift"
exec "$OUT" "$@"
