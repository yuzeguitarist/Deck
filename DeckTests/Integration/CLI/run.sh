#!/bin/sh
# Tests deckclip against the app: run.sh path/to/Deck.app [path/to/deckclip]
# The app has to be a Debug build. Without a second argument deckclip is built first.
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)
DECK_APP=$(CDPATH= cd -- "$1" && pwd)
if [ $# -gt 1 ]; then
    DECKCLIP=$2
else
    cargo build --locked --manifest-path "$project_root/deckclip/Cargo.toml" -p deckclip
    DECKCLIP="$project_root/deckclip/target/debug/deckclip"
fi
export DECK_APP DECKCLIP
exec python3 "$project_root/DeckTests/Integration/CLI/test_deckclip.py"
