#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/deck-hex-color-bench"
swiftc -parse-as-library -O -framework AppKit -framework SwiftUI \
  -o "$OUT" \
  "$ROOT/Deck/Core/Support/NSColor+Hex.swift" \
  "$ROOT/benchmarks/micro/HexColorBench.swift"
exec "$OUT"
