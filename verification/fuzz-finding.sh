#!/usr/bin/env bash
set -euo pipefail

for artifact in "$1"/*; do
    [[ -f "$artifact" ]] || continue
    name="${artifact##*/}"
    if [[ "$name" =~ ^(crash|timeout|oom|leak)-[0-9a-f]{40}$ ]]; then
        printf '%s\n' "$name"
        break
    fi
done
