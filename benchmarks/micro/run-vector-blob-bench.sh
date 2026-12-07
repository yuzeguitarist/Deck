#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/deck-vector-blob-bench"
swiftc -O -o "$OUT" \
  "$ROOT/Deck/Core/Support/Float32LittleEndian.swift" \
  "$ROOT/benchmarks/micro/VectorBlobBench.swift"
exec "$OUT"
