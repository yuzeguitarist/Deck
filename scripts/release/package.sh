#!/usr/bin/env bash
# Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

# Builds Deck.dmg, the file that is published as a release.
#
#   scripts/release/package.sh                 every step
#   scripts/release/package.sh build sign …    these steps, in this order
#
#   build      archives the universal Release app and adds deckclip, Orbit and the third-party notices
#   sign       signs the app
#   image      puts the app into a signed disk image
#   notarize   has Apple notarize the image, and staples the ticket to it
#   verify     checks the finished image the way a Mac that downloads it does
#
# Results, in build/release/ (ignored by Git): Deck.dmg and Deck.app.dSYM. The steps share a folder
# outside the checkout: Release builds shorten every path inside it, and dsymutil would look for the
# modules it needs in the wrong place.
#
# SIGN_IDENTITY   The certificate to sign with. Default: the Developer ID Application certificate of
#                 the project's team. "-" signs ad hoc, for a test on this Mac: such an image is not
#                 notarized, has no iCloud entitlements, and other Macs refuse it.
# PROVISIONING_PROFILE
#                 Developer ID provisioning profile for com.yuzeguitar.Deck with Production CloudKit.
#                 When unset, the script searches Xcode's installed Provisioning Profiles folder.
# NOTARY_PROFILE  notarytool's keychain profile. Default: deck-notary.
# NOTARY_KEY_FILE, NOTARY_KEY_ID, NOTARY_ISSUER_ID
#                 An App Store Connect API key, used instead of the profile when set.

set -euo pipefail

# The Orbit that Deck's settings install, from its public release.
readonly ORBIT_VERSION=1.7
readonly ORBIT_SHA256=6aa3e5dc4058264e43aff46ccdea072214f86eb4210128d15a79a36e3f4e283a

cd "$(dirname "${BASH_SOURCE[0]}")/../.."
WORK="$(cd "${RUNNER_TEMP:-${TMPDIR:-/tmp}}" && pwd -P)/deck-release"
readonly OUT="$PWD/build/release" WORK
readonly APP="$WORK/Deck.app"
readonly DMG="$OUT/Deck.dmg"
VERSION="$(python3 scripts/release/project.py version)"
TEAM="$(python3 scripts/release/project.py team)"
readonly VERSION TEAM
# What codesign demands of code from this team, signed with a Developer ID.
readonly DEVELOPER_ID="=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$TEAM\""
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning | sed -n "s/.*\"\(Developer ID Application: .* ($TEAM)\)\".*/\1/p" | head -1)"
fi
# macOS binds App Sandbox containers to the signing identity. Reserve a
# separate identifier for the Developer ID runner so ad-hoc builds never claim its container.
RUNNER_BUNDLE_ID=com.yuzeguitar.Deck.PluginRunner.distribution
if [[ "$SIGN_IDENTITY" == - ]]; then
  RUNNER_BUNDLE_ID=com.yuzeguitar.Deck.PluginRunner
fi
readonly RUNNER_BUNDLE_ID

fail() {
  echo "error: $*" >&2
  exit 1
}

is_test() {
  [[ "$SIGN_IDENTITY" == - ]]
}

# Mounts the image $1 at $2. It is unmounted when the script stops early, too.
mount_image() {
  mkdir -p "$2"
  diskutil image attach --readOnly --nobrowse --mountPoint "$2" "$1" >/dev/null
  # shellcheck disable=SC2064 # the mount point is the one of now
  trap "diskutil eject force '$2' >/dev/null 2>&1 || true" EXIT
}

unmount_image() {
  diskutil eject "$1" >/dev/null
  trap - EXIT
}

codesign_code() {
  local timestamp=--timestamp
  if is_test; then timestamp=--timestamp=none; fi
  codesign --force --sign "$SIGN_IDENTITY" "$timestamp" "$@"
}

build() {
  rm -rf "$OUT" "$WORK"
  mkdir -p "$OUT" "$WORK"

  # Ad hoc, so that Xcode needs no certificate and still writes the entitlements the project asks for.
  xcodebuild archive -quiet \
    -project Deck.xcodeproj -scheme Deck -configuration Release -destination 'generic/platform=macOS' \
    -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile \
    -derivedDataPath "$WORK/DerivedData" -archivePath "$WORK/Deck.xcarchive" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
    DECK_PLUGIN_RUNNER_BUNDLE_IDENTIFIER="$RUNNER_BUNDLE_ID"
  ditto "$WORK/Deck.xcarchive/Products/Applications/Deck.app" "$APP"
  ditto "$WORK/Deck.xcarchive/dSYMs/Deck.app.dSYM" "$OUT/Deck.app.dSYM"
  codesign -d --entitlements "$WORK/Deck.entitlements" --xml "$APP" 2>/dev/null
  if grep -q get-task-allow "$WORK/Deck.entitlements"; then
    fail "the Release app allows debuggers to attach"
  fi

  echo "Building deckclip"
  local target slices=()
  for target in aarch64-apple-darwin x86_64-apple-darwin; do
    (cd deckclip && rustup target add "$target" && cargo build --release --locked -p deckclip --target "$target")
    slices+=("deckclip/target/$target/release/deckclip")
  done
  lipo -create "${slices[@]}" -output "$APP/Contents/Resources/deckclip"

  echo "Adding Orbit $ORBIT_VERSION"
  curl --fail --silent --show-error --location --retry 3 --output "$WORK/Orbit.dmg" \
    "https://github.com/yuzeguitarist/Orbit/releases/download/v$ORBIT_VERSION/Orbit.dmg"
  echo "$ORBIT_SHA256  $WORK/Orbit.dmg" | shasum -a 256 --check --quiet
  mount_image "$WORK/Orbit.dmg" "$WORK/Orbit"
  codesign --verify --deep --strict --test-requirement "$DEVELOPER_ID" "$WORK/Orbit/Orbit.app"
  ditto -c -k --norsrc --noextattr --noqtn --keepParent "$WORK/Orbit/Orbit.app" "$APP/Contents/Resources/OrbitApp.zip"
  unmount_image "$WORK/Orbit"

  echo "Adding the third-party notices"
  python3 -B scripts/check_third_party_notices.py
  ditto THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/THIRD_PARTY_NOTICES.md"
}

sign() {
  [[ -n "$SIGN_IDENTITY" ]] || fail "no Developer ID Application certificate of team $TEAM in the keychain"
  echo "Signing with $SIGN_IDENTITY"
  codesign_code --options runtime "$APP/Contents/Resources/deckclip"
  codesign_code --options runtime "$APP/Contents/Helpers/DeckAgent"
  codesign_code --options runtime --entitlements Config/DeckPluginRunner.entitlements "$APP/Contents/Helpers/DeckPluginRunner"
  if is_test; then
    rm -f "$APP/Contents/embedded.provisionprofile"
    codesign_code --options runtime --entitlements "$WORK/Deck.entitlements" "$APP"
  else
    local profile="${PROVISIONING_PROFILE:-}"
    if [[ -z "$profile" ]]; then
      profile="$(python3 scripts/release/icloud.py find --team "$TEAM" --identity "$SIGN_IDENTITY")"
    else
      python3 scripts/release/icloud.py validate --profile "$profile" --team "$TEAM" --identity "$SIGN_IDENTITY"
    fi
    echo "Embedding provisioning profile: $profile"
    install -m 0644 "$profile" "$APP/Contents/embedded.provisionprofile"
    python3 scripts/release/icloud.py render \
      --template Config/Deck-iCloud.entitlements --base "$WORK/Deck.entitlements" \
      --output "$WORK/Deck-iCloud.entitlements" --team "$TEAM"
    codesign_code --options runtime --generate-entitlement-der --entitlements "$WORK/Deck-iCloud.entitlements" "$APP"
  fi
}

image() {
  echo "Building the disk image"
  rm -rf "$WORK/venv" "$DMG"
  python3 -m venv "$WORK/venv"
  "$WORK/venv/bin/pip" install --quiet --disable-pip-version-check --require-hashes --only-binary :all: \
    --requirement scripts/release/dmg/requirements.txt
  "$WORK/venv/bin/dmgbuild" --settings scripts/release/dmg/settings.py \
    -D app="$APP" -D folder="$PWD/scripts/release/dmg" "Deck Installer" "$DMG"
  codesign_code "$DMG"
}

notarize() {
  if is_test; then
    echo "Signed ad hoc: not notarized"
    return
  fi
  local key=(--keychain-profile "${NOTARY_PROFILE:-deck-notary}")
  if [[ -n "${NOTARY_KEY_FILE:-}" ]]; then
    key=(--key "$NOTARY_KEY_FILE" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
  fi
  echo "Waiting for Apple to notarize the image"
  local result id status
  result="$(xcrun notarytool submit "$DMG" --wait --timeout 2h --output-format json "${key[@]}")"
  id="$(plutil -extract id raw - <<<"$result")"
  status="$(plutil -extract status raw - <<<"$result")"
  if [[ "$status" != Accepted ]]; then
    xcrun notarytool log "$id" "${key[@]}" >&2 || true
    fail "notarization $id: $status"
  fi
  xcrun stapler staple "$DMG"
}

verify() {
  echo "Checking the image"
  local app="$WORK/image/Deck.app" clip runner agent
  runner="$app/Contents/Helpers/DeckPluginRunner"
  agent="$app/Contents/Helpers/DeckAgent"
  mount_image "$DMG" "$WORK/image"
  codesign --verify --deep --strict "$app"
  codesign --verify --test-requirement "=identifier \"$RUNNER_BUNDLE_ID\"" "$runner"
  [[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" == "$VERSION" ]] ||
    fail "the app in the image is not version $VERSION"
  [[ "$(lipo -archs "$app/Contents/MacOS/Deck")" == "x86_64 arm64" ]] || fail "Deck is not universal"
  [[ "$(lipo -archs "$runner")" == "x86_64 arm64" ]] || fail "DeckPluginRunner is not universal"
  [[ "$(lipo -archs "$agent")" == "x86_64 arm64" ]] || fail "DeckAgent is not universal"
  [[ "$(lipo -archs "$app/Contents/Resources/deckclip")" == "x86_64 arm64" ]] || fail "deckclip is not universal"
  "$agent" --self-test >/dev/null || fail "DeckAgent self-test failed"
  clip="$("$app/Contents/Resources/deckclip" --version)"
  cmp -s THIRD_PARTY_NOTICES.md "$app/Contents/Resources/THIRD_PARTY_NOTICES.md" ||
    fail "the app in the image does not carry the third-party notices"
  [[ "$(readlink "$WORK/image/Applications")" == /Applications ]] || fail "the image has no Applications link"
  if is_test; then
    echo "Signed ad hoc: Gatekeeper's checks are skipped"
  else
    codesign --verify --test-requirement "$DEVELOPER_ID" "$app"
    codesign --verify --test-requirement "$DEVELOPER_ID" "$runner"
    codesign --verify --test-requirement "$DEVELOPER_ID" "$agent"
    codesign --verify --test-requirement "$DEVELOPER_ID" "$app/Contents/Resources/deckclip"
    codesign --verify --test-requirement "$DEVELOPER_ID" "$DMG"
    xcrun stapler validate "$DMG"
    spctl --assess --type open --context context:primary-signature --verbose "$DMG"
    spctl --assess --type execute --verbose "$app"
    [[ -f "$app/Contents/embedded.provisionprofile" ]] || fail "the signed app has no embedded.provisionprofile"
    codesign -d --entitlements "$WORK/verify-deck.entitlements" --xml "$app" 2>/dev/null
    python3 scripts/release/icloud.py verify \
      --entitlements "$WORK/verify-deck.entitlements" \
      --profile "$app/Contents/embedded.provisionprofile" \
      --team "$TEAM"
    echo "Deck: Production iCloud entitlements and provisioning profile verified"
  fi
  codesign -d --entitlements "$WORK/plugin-runner.entitlements" --xml "$runner" 2>/dev/null
  python3 - "$runner" "$WORK/plugin-runner.entitlements" <<'PY'
import json
import plistlib
import subprocess
import sys

with open(sys.argv[2], "rb") as file:
    entitlements = plistlib.load(file)
if entitlements != {
    "com.apple.security.app-sandbox": True,
    "com.apple.security.cs.allow-jit": True,
}:
    sys.exit("DeckPluginRunner has unexpected signed entitlements")

request = {
    "script": "function transform(input) { return input.toUpperCase(); }",
    "input": "deck smoke test",
    "allowFetch": False,
    "timeout": 2,
    "maxOutputLength": 100,
}
result = subprocess.run(
    [sys.argv[1]], input=json.dumps(request) + "\n", text=True, capture_output=True,
    check=True, timeout=10, cwd="/", env={},
)
reply = json.loads(result.stdout)
if not (reply.get("done") and reply.get("success") and reply.get("output") == "DECK SMOKE TEST"):
    sys.exit("DeckPluginRunner did not return the expected transform")
print("DeckPluginRunner: signed entitlements and transform verified")
PY
  unmount_image "$WORK/image"
  echo "Deck $VERSION with $clip: $DMG, $(du -h "$DMG" | cut -f1 | tr -d ' ')"
  shasum -a 256 "$DMG"
}

if [[ $# -eq 0 ]]; then
  set -- build sign image notarize verify
fi
for step in "$@"; do
  case "$step" in
    build | sign | image | notarize | verify) "$step" ;;
    *) fail "unknown step: $step" ;;
  esac
done
