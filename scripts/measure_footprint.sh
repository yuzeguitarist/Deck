#!/bin/sh
# Samples Deck's memory footprint (the number Activity Monitor shows as "Memory").
#
#   scripts/measure_footprint.sh            one sample with the top categories
#   scripts/measure_footprint.sh 30         one sample every second for 30 seconds
#
# Typical use: run once with the panel closed, open the panel and scroll the
# history, close it, wait ~10 s (deferred cleanup), and sample again.
set -eu

pid=$(pgrep -x Deck | head -1) || { echo "Deck is not running" >&2; exit 1; }

if [ "${1:-}" = "" ]; then
    footprint -p "$pid" | sed -n '2p;5,16p'
    exit 0
fi

i=0
while [ "$i" -lt "$1" ]; do
    printf '%s  ' "$(date +%H:%M:%S)"
    footprint -p "$pid" | sed -n '2p' | sed 's/.*Footprint: //'
    i=$((i + 1))
    sleep 1
done
