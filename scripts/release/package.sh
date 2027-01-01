#!/usr/bin/env bash
# Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

# Builds Deck.dmg, the file that is published as a release.
#
#   scripts/release/package.sh                 every step
#   scripts/release/package.sh build sign …    these steps, in this order
#
#   build           archives the universal Release app and adds deckclip, Orbit and the third-party notices
#   sign            signs the app
#   notarize-app    has Apple notarize the app, and staples the ticket to it
#   image           puts the app into a signed disk image
#   notarize-image  has Apple notarize the image, and staples the ticket to it
#   verify          checks the finished image the way a Mac that downloads it does
#   smoke           launches the signed app from the image and tests basic runtime functions
#
# The app leaves the image when it is installed, so each of them carries a ticket of its own. Without one, macOS has to
# ask Apple when the app is first opened, and refuses the app if it cannot.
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
readonly ORBIT_VERSION=1.9
readonly ORBIT_SHA256=9124c9eb42d5b82d8d2750ecdfd2e5033a4462ef10bec67e0d77f08a8f15dc78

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

# Has Apple notarize the file $1, and staples the ticket to $2.
notarize() {
  if is_test; then
    echo "Signed ad hoc: not notarized"
    return
  fi
  local key=(--keychain-profile "${NOTARY_PROFILE:-deck-notary}")
  if [[ -n "${NOTARY_KEY_FILE:-}" ]]; then
    key=(--key "$NOTARY_KEY_FILE" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
  fi
  echo "Waiting for Apple to notarize $(basename "$2")"
  local result id status
  result="$(xcrun notarytool submit "$1" --wait --timeout 2h --output-format json "${key[@]}")"
  id="$(plutil -extract id raw - <<<"$result")"
  status="$(plutil -extract status raw - <<<"$result")"
  if [[ "$status" != Accepted ]]; then
    xcrun notarytool log "$id" "${key[@]}" >&2 || true
    fail "notarization $id: $status"
  fi
  xcrun stapler staple "$2"
}

notarize_app() {
  # Apple takes an app only inside an archive.
  ditto -c -k --keepParent "$APP" "$WORK/Deck.zip"
  notarize "$WORK/Deck.zip" "$APP"
}

notarize_image() {
  notarize "$DMG" "$DMG"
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
  for icon in AppIconLight@2x.png AppIconDark@2x.png; do
    [[ -s "$app/Contents/Resources/$icon" ]] || fail "the app in the image is missing $icon"
  done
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
    xcrun stapler validate "$app"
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

smoke() {
  echo "Running Release app launch smoke test"
  local smoke_root smoke_home smoke_app
  smoke_root="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/deck-smoke.XXXXXX")"
  # Unix socket sun_path is limited to 104 bytes on macOS, so keep the isolated home short.
  smoke_home="$(mktemp -d /tmp/ds.XXXXXX)"
  smoke_app="$smoke_root/Deck.app"
  mount_image "$DMG" "$WORK/image"
  ditto "$WORK/image/Deck.app" "$smoke_app"
  unmount_image "$WORK/image"

  # shellcheck disable=SC2064 # clean up these exact temporary directories on exit
  trap "rm -rf '$smoke_root' '$smoke_home'" EXIT
  python3 - "$smoke_app" "$smoke_home" "$smoke_root/deck.log" "$smoke_root/prefs-backup.plist" "$VERSION" <<'PY'
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

app = Path(sys.argv[1])
home = Path(sys.argv[2])
log_path = Path(sys.argv[3])
prefs_backup = Path(sys.argv[4])
expected_version = sys.argv[5]

bundle_id = "com.yuzeguitar.Deck"
app_bin = app / "Contents/MacOS/Deck"
clip_bin = app / "Contents/Resources/deckclip"
support_dir = home / "Library/Application Support/Deck"
sock_path = support_dir / "deckclip.sock"
token_path = support_dir / "deckclip_token"
crash_dir = Path.home() / "Library/Logs/DiagnosticReports"

def existing_crashes():
    if not crash_dir.is_dir():
        return set()
    return {p.name for p in crash_dir.glob("Deck-*.ips")}

crashes_before = existing_crashes()

# UserDefault<Bool> reads object(forKey:) as? Bool, which requires real CFBoolean values in
# cfprefsd rather than NSArgumentDomain strings (-cliBridgeEnabled YES). Snapshot and restore
# the app's preference domain around the smoke test.
had_prefs = subprocess.run(
    ["defaults", "export", bundle_id, str(prefs_backup)],
    capture_output=True,
    check=False,
).returncode == 0

smoke_bool_prefs = {
    "hasLaunchedBefore": True,
    "cliBridgeEnabled": True,
    "cloudSyncEnabled": False,
    "nearbySyncEnabled": False,
    "launchAtLogin": False,
    "securityModeEnabled": False,
}
for key, value in smoke_bool_prefs.items():
    subprocess.run(
        ["defaults", "write", bundle_id, key, "-bool", "true" if value else "false"],
        check=True,
    )

app_env = os.environ | {
    "HOME": str(home),
    "CFFIXED_USER_HOME": str(home),
    "MallocSpaceEfficient": "1",
}
app_args = [str(app_bin), "-AppleLanguages", "(en)"]

def tail_log():
    parts = []
    if support_dir.is_dir():
        parts.append("support_dir files: " + ", ".join(sorted(p.name for p in support_dir.iterdir())))
    if log_path.is_file():
        parts.append(log_path.read_text(errors="replace")[-4000:])
    return "\n".join(parts) or "(no log output)"

with log_path.open("wb") as log_file:
    proc = subprocess.Popen(app_args, env=app_env, stdout=log_file, stderr=subprocess.STDOUT)

try:
    deadline = time.monotonic() + 30.0
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            sys.exit(f"Release Deck.app exited early with code {proc.returncode}:\n{tail_log()}")
        if sock_path.exists() and token_path.exists():
            break
        time.sleep(0.2)
    else:
        sys.exit(f"Release Deck.app did not start its CLI bridge within 30s:\n{tail_log()}")

    clip_env = {k: os.environ[k] for k in ("PATH", "TMPDIR") if k in os.environ} | {
        "HOME": str(home),
        "DECKCLIP_LANG": "en",
        "DECKCLIP_DISABLE_COMPLETION_SOUND": "1",
        "DECKCLIP_SOCKET": str(sock_path),
        "DECKCLIP_TOKEN": str(token_path),
    }

    def run_clip(*args, stdin_text="", expect_code=0):
        res = subprocess.run(
            [str(clip_bin), *args],
            input=stdin_text,
            text=True,
            capture_output=True,
            env=clip_env,
            timeout=15,
            check=False,
        )
        if res.returncode != expect_code:
            sys.exit(
                f"deckclip {' '.join(args)} exited {res.returncode} (expected {expect_code})\n"
                f"stdout: {res.stdout}\nstderr: {res.stderr}\napp log:\n{tail_log()}"
            )
        return res.stdout

    # Retry health briefly in case the socket file appeared right before listen() completed.
    health_out = ""
    for attempt in range(10):
        res = subprocess.run(
            [str(clip_bin), "health"],
            text=True,
            capture_output=True,
            env=clip_env,
            timeout=10,
            check=False,
        )
        if res.returncode == 0:
            health_out = res.stdout
            break
        if attempt == 9:
            sys.exit(f"deckclip health failed: {res.stderr}\napp log:\n{tail_log()}")
        time.sleep(0.3)

    if "Connected to Deck" not in health_out or expected_version not in health_out:
        sys.exit(f"unexpected deckclip health output: {health_out!r}")

    payload = "deck release smoke test\n"
    run_clip("write", "--raw", "--title", "Release Smoke", stdin_text=payload)

    listed_raw = json.loads(run_clip("list", "-n", "5", "--json"))
    listed = listed_raw.get("data") if isinstance(listed_raw.get("data"), dict) else listed_raw
    items = listed.get("items") or []
    if not items or items[0].get("custom_title") != "Release Smoke":
        sys.exit(f"smoke item missing from deckclip list: {listed_raw!r}")
    item_id = str(items[0]["item_id"])

    found_raw = json.loads(run_clip("search", "deck release smoke test", "--json"))
    found = found_raw.get("data") if isinstance(found_raw.get("data"), dict) else found_raw
    found_ids = [str(it.get("item_id")) for it in (found.get("items") or [])]
    if item_id not in found_ids:
        sys.exit(f"smoke item {item_id} missing from deckclip search: {found_raw!r}")

    got = run_clip("get", item_id)
    if got != payload:
        sys.exit(f"deckclip get returned {got!r}, expected {payload!r}")

    run_clip("delete", item_id, "--yes")
    run_clip("get", item_id, expect_code=1)

    if proc.poll() is not None:
        sys.exit(f"Release Deck.app crashed during smoke test (code {proc.returncode}):\n{tail_log()}")

    proc.terminate()
    try:
        rc = proc.wait(timeout=15)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait(timeout=5)
        sys.exit(f"Release Deck.app did not exit cleanly after SIGTERM:\n{tail_log()}")

    if rc not in (0, -signal.SIGTERM):
        sys.exit(f"Release Deck.app terminated abnormally with code {rc}:\n{tail_log()}")

    new_crashes = sorted(existing_crashes() - crashes_before)
    if new_crashes:
        sys.exit(f"new Deck crash report(s) written during smoke test: {new_crashes}")

    print(f"Release Deck.app {expected_version}: launch, handshake, write, search, get, delete, and shutdown verified")
finally:
    if proc.poll() is None:
        proc.kill()
        proc.wait(timeout=5)
    if had_prefs and prefs_backup.is_file():
        subprocess.run(["defaults", "import", bundle_id, str(prefs_backup)], check=False)
    else:
        subprocess.run(["defaults", "delete", bundle_id], capture_output=True, check=False)
PY
  rm -rf "$smoke_root" "$smoke_home"
  trap - EXIT
}

if [[ $# -eq 0 ]]; then
  set -- build sign notarize-app image notarize-image verify
fi
for step in "$@"; do
  case "$step" in
    build | sign | notarize-app | image | notarize-image | verify | smoke) "${step/-/_}" ;;
    *) fail "unknown step: $step" ;;
  esac
done
