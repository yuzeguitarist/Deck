#!/usr/bin/env bash
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
audit_tmp="$(mktemp -d)"
trap 'rm -rf "$audit_tmp"' EXIT

# Override per-directory policies so a new lockfile cannot introduce implicit ignores.
: > "$audit_tmp/osv-scanner.toml"
tracked_lockfiles="$audit_tmp/lockfiles"
git ls-files -z -- ':(glob)**/Cargo.lock' ':(glob)**/Package.resolved' \
  ':(glob)**/package-lock.json' ':(glob)**/npm-shrinkwrap.json' ':(glob)**/requirements.txt' > "$tracked_lockfiles"

lockfiles=()
while IFS= read -r -d '' lockfile; do
  lockfiles+=("--lockfile=:$lockfile")
done < "$tracked_lockfiles"

test -f deckclip/Cargo.lock
test -f Deck.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved

# The bundled sqlite-vec source has local changes. Audit the upstream commit from
# its generated header and the published package from the corresponding release.
python3 - "$audit_tmp/osv-scanner.json" <<'PY'
import json
from pathlib import Path
import re
import sys

header = Path("Deck/ThirdParty/sqlite-vec/sqlite-vec.h").read_text(encoding="utf-8")
version = re.search(r'^#define SQLITE_VEC_VERSION "v?([^"]+)"$', header, re.MULTILINE)
revision = re.search(r'^#define SQLITE_VEC_SOURCE "([0-9a-f]{40})"$', header, re.MULTILINE)
if version is None or revision is None:
    raise SystemExit("Cannot read sqlite-vec upstream version and revision from its header")

packages = [
    {"package": {"name": "https://github.com/asg017/sqlite-vec", "commit": revision[1]}},
    {"package": {"name": "sqlite-vec", "ecosystem": "crates.io", "version": version[1]}},
]
Path(sys.argv[1]).write_text(json.dumps({"results": [{"packages": packages}]}), encoding="utf-8")
PY

# Read lockfiles only. Rust call analysis would build PR-supplied code.
osv-scanner scan source --no-call-analysis=go --no-call-analysis=rust --no-resolve --all-vulns \
  --config="$audit_tmp/osv-scanner.toml" --lockfile="osv-scanner:$audit_tmp/osv-scanner.json" "${lockfiles[@]}"
