#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/deck-semantic-rank-bench"
swiftc -O -framework AppKit -framework SwiftUI -framework NaturalLanguage -framework Accelerate \
  -o "$OUT" \
  "$ROOT/Deck/Core/Support/Character+Chinese.swift" \
  "$ROOT/Deck/Core/Support/SHA256HexDigits.swift" \
  "$ROOT/Deck/Clipboard/Search/SemanticSearchService.swift" \
  "$ROOT/benchmarks/micro/SemanticRankBench.swift"
exec "$OUT" "$@"
