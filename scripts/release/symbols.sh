#!/usr/bin/env bash
# Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

# Fetches the debug symbols of a release, for reading its crash reports.
#
#   scripts/release/symbols.sh 1.4.7    writes Deck-1.4.7.dSYM to the current folder
#
# The Release workflow publishes them encrypted; the password is in the keychain of the Mac that ran setup.sh.

set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: scripts/release/symbols.sh <version>" >&2
  exit 1
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

gh release download "v$1" --repo yuzeguitarist/Deck --pattern Deck.dSYM.zip.enc --dir "$work"
SYMBOLS_PASSWORD="$(security find-generic-password -s deck-release-symbols -w)"
export SYMBOLS_PASSWORD
openssl enc -d -aes-256-cbc -pbkdf2 -iter 600000 -pass env:SYMBOLS_PASSWORD -in "$work/Deck.dSYM.zip.enc" -out "$work/symbols.zip"
ditto -x -k "$work/symbols.zip" "$work/symbols"
mv "$work/symbols/Deck.app.dSYM" "Deck-$1.dSYM"
dwarfdump --uuid "Deck-$1.dSYM"
