#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/deck-sha256-hex-bench"
swiftc -O -framework AppKit -framework SwiftUI \
  -o "$OUT" \
  "$ROOT/Core/Support/Extensions.swift" \
  "$ROOT/Benchmarks/Perf50/SHA256HexBench.swift"
exec "$OUT"
