#!/usr/bin/env bash
# Measures how long deckclip takes to draw a long answer while it arrives.
#   DECKCLIP_PERF_KILOBYTES=256  how long the answer is
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
exec "${CARGO:-cargo}" test --release -p deckclip chat_render_perf_report -- --ignored --nocapture
