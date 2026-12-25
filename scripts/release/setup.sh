#!/usr/bin/env bash
# Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

# Gives the Release workflow what it signs and notarizes with. The owner of the repository runs this once, on the
# Mac that has the Developer ID certificate, and again when the certificate or the key is replaced. Apple issues the
# certificate for one year, and the provisioning profile has to name the new one.
#
#   scripts/release/setup.sh
#
# It creates the environment "release", which only workflows on main can use, and stores these secrets there:
#
#   DEVELOPER_ID_CERTIFICATE, DEVELOPER_ID_PASSWORD   the Developer ID Application certificate with its key
#   DEVELOPER_ID_PROVISIONING_PROFILE                 the Developer ID provisioning profile for iCloud sync
#   NOTARY_KEY, NOTARY_KEY_ID, NOTARY_ISSUER_ID       an App Store Connect API key
#   SYMBOLS_PASSWORD                                  encrypts the debug symbols; symbols.sh reads it from the keychain
#   DECK_DIAGNOSTICS_UPLOAD_TOKEN                     the token in Config/Secrets.xcconfig
#   DECK_UPDATE_SIGNING_KEY                           Ed25519 private key (PEM) that signs Deck.dmg.sig
#
# Each value goes from the keychain or its file to GitHub without being shown or written elsewhere.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

readonly REPOSITORY=yuzeguitarist/Deck
readonly SYMBOLS_ITEM=deck-release-symbols

fail() {
  echo "error: $*" >&2
  exit 1
}

confirm() {
  local answer
  read -r -p "$1 [y/N] " answer
  [[ "$answer" == [yY]* ]]
}

# Stores standard input as a secret.
store() {
  gh secret set "$1" --repo "$REPOSITORY" --env release
}

# What may use an environment, one kind and name per line.
allowed_refs() {
  gh api "$1" --jq '.branch_policies[] | "\(.type) \(.name)"'
}

create_environment() {
  gh api --method PUT "repos/$REPOSITORY/environments/release" --input - >/dev/null \
    <<<'{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}'
  local policies="repos/$REPOSITORY/environments/release/deployment-branch-policies" allowed
  allowed="$(allowed_refs "$policies")"
  if [[ -z "$allowed" ]]; then
    gh api --method POST "$policies" -f name=main -f type=branch >/dev/null
    allowed="$(allowed_refs "$policies")"
  fi
  [[ "$allowed" == "branch main" ]] || fail "only the branch main may use the environment release, but its settings allow: $allowed"
}

store_signing_credentials() {
  local team identity cert_hash file password certificate
  team="$(python3 scripts/release/project.py team)"
  identity="$(security find-identity -v -p codesigning | sed -n "s/.*\"\(Developer ID Application: .* ($team)\)\".*/\1/p" | sort -u)"
  [[ -n "$identity" ]] || fail "this Mac has no Developer ID Application certificate of team $team"
  [[ "$identity" != *$'\n'* ]] || fail "Developer ID Application certificates of team $team have different names: $identity"
  # Renewed certificates share the name. identity.swift exports the same one: the one that expires last.
  cert_hash="$(swift scripts/release/identity.swift --fingerprint "$identity")"
  file="$(python3 scripts/release/icloud.py find --team "$team" --identity "$cert_hash" 2>/dev/null || true)"
  if [[ -n "$file" ]]; then
    echo "Found matching Developer ID provisioning profile: $file"
  else
    echo "Download the Developer ID (macOS Direct Distribution) provisioning profile for com.yuzeguitar.Deck"
    echo "with CloudKit (iCloud.app.deckclip.Deck) and Push Notifications enabled from Apple Developer."
    read -r -e -p "The downloaded file, *.provisionprofile: " file
    file="${file/#\~/$HOME}"
  fi
  # Validate the profile against the exact selected certificate before storing either secret.
  python3 scripts/release/icloud.py validate --profile "$file" --team "$team" --identity "$cert_hash"
  echo "macOS now asks for your login password to export the key of this certificate: $identity"
  password="$(openssl rand -hex 24)"
  certificate="$(swift scripts/release/identity.swift "$identity" <<<"$password")"
  printf '%s' "$certificate" | store DEVELOPER_ID_CERTIFICATE
  printf '%s' "$password" | store DEVELOPER_ID_PASSWORD
  base64 <"$file" | tr -d '\n' | store DEVELOPER_ID_PROVISIONING_PROFILE
}

store_notary_key() {
  local file key_id issuer
  echo "Create a team key with the role Developer at https://appstoreconnect.apple.com/access/integrations/api"
  echo "and download it. Apple offers the download once."
  read -r -e -p "The downloaded file, AuthKey_….p8: " file
  file="${file/#\~/$HOME}"
  [[ -f "$file" ]] || fail "no such file: $file"
  key_id="$(basename "$file" .p8)"
  key_id="${key_id#AuthKey_}"
  read -r -p "The Issuer ID, shown above the list of keys: " issuer
  xcrun notarytool history --key "$file" --key-id "$key_id" --issuer "$issuer" >/dev/null || fail "Apple does not accept this key"
  store NOTARY_KEY <"$file"
  printf '%s' "$key_id" | store NOTARY_KEY_ID
  printf '%s' "$issuer" | store NOTARY_ISSUER_ID
  echo "GitHub has the key. Move $file to a safe place or delete it."
}

store_symbols_password() {
  if ! security find-generic-password -s "$SYMBOLS_ITEM" >/dev/null 2>&1; then
    security -i >/dev/null <<<"add-generic-password -s $SYMBOLS_ITEM -a deck -w $(openssl rand -hex 24)"
  fi
  security find-generic-password -s "$SYMBOLS_ITEM" -w | tr -d '\n' | store SYMBOLS_PASSWORD
}

store_diagnostics_token() {
  local token=""
  if [[ -f Config/Secrets.xcconfig ]]; then
    token="$(sed -n 's/^DECK_DIAGNOSTICS_UPLOAD_TOKEN *= *//p' Config/Secrets.xcconfig)"
  fi
  if [[ -z "$token" ]]; then
    echo "Config/Secrets.xcconfig has no token: releases are built without diagnostics uploads."
    return
  fi
  printf '%s' "$token" | store DECK_DIAGNOSTICS_UPLOAD_TOKEN
}

store_update_signing_key() {
  local key_file="deck-update-signing-PRIVATE.pem"
  if [[ ! -f "$key_file" ]]; then
    local openssl_bin
    openssl_bin="$(python3 -c 'import sys; sys.path.insert(0, "scripts/release"); import sign_update; print(sign_update.find_openssl())')"
    umask 077
    "$openssl_bin" genpkey -algorithm ED25519 -out "$key_file"
    chmod 600 "$key_file"
    echo "Generated $key_file (gitignored). Back it up securely and update the pinned public key in UpdateReleaseSignature.swift and scripts/release/sign_update.py."
  fi
  store DECK_UPDATE_SIGNING_KEY <"$key_file"
}

[[ -t 0 && -t 1 ]] || fail "setup.sh asks questions; run it in a terminal"
[[ "$(gh api "repos/$REPOSITORY" --jq .permissions.admin)" == true ]] || fail "gh is not signed in as an owner of $REPOSITORY"

confirm "Create the environment release in $REPOSITORY?" || exit 1
create_environment
if confirm "Store the Developer ID certificate and iCloud provisioning profile of this Mac?"; then store_signing_credentials; fi
if confirm "Store an App Store Connect API key for notarization?"; then store_notary_key; fi
if confirm "Store a password for the debug symbols, and keep it in this Mac's keychain?"; then store_symbols_password; fi
if confirm "Store the diagnostics token of Config/Secrets.xcconfig?"; then store_diagnostics_token; fi
if confirm "Store the Ed25519 update signing key (deck-update-signing-PRIVATE.pem)?"; then store_update_signing_key; fi

echo
gh secret list --repo "$REPOSITORY" --env release
echo "Try it: run the Release workflow with Publish switched off."
