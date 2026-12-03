#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/deck-hex-color-bench"
swiftc -parse-as-library -O -framework AppKit -framework SwiftUI \
  -o "$OUT" \
  "$ROOT/Core/Support/Extensions.swift" \
  "$ROOT/Benchmarks/Perf50/HexColorBench.swift"
exec "$OUT"
