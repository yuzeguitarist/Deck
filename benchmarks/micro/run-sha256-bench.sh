#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/deck-sha256-hex-bench"
swiftc -O -framework AppKit -framework SwiftUI \
  -o "$OUT" \
  "$ROOT/Deck/Core/Support/Extensions.swift" \
  "$ROOT/benchmarks/micro/SHA256HexBench.swift"
exec "$OUT"
