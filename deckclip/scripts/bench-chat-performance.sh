#!/usr/bin/env bash
# Measures how long deckclip takes to draw a long answer and a long chat while they arrive.
#   DECKCLIP_PERF_KILOBYTES=256  how long the answer is
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
exec "${CARGO:-cargo}" test --release -p deckclip perf_report -- --ignored --nocapture
