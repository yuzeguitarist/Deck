#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/deck-vector-blob-bench"
swiftc -O -o "$OUT" \
  "$ROOT/Core/Support/Float32LittleEndian.swift" \
  "$ROOT/Benchmarks/Perf50/VectorBlobBench.swift"
exec "$OUT"
