#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/deck-semantic-rank-bench"
swiftc -O -framework AppKit -framework SwiftUI -framework NaturalLanguage -framework Accelerate \
  -o "$OUT" \
  "$ROOT/Core/Support/Extensions.swift" \
  "$ROOT/Services/Search/SemanticSearchService.swift" \
  "$ROOT/Benchmarks/Perf50/SemanticRankBench.swift"
exec "$OUT" "$@"
