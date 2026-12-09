#!/usr/bin/env python3
# Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.
"""Check that THIRD_PARTY_NOTICES.md names every component that a release ships.

    scripts/check_third_party_notices.py

It compares the file with what the build uses: the Rust crates of deckclip for both macOS targets
(`cargo tree`, normal and build dependencies), the Swift package versions that Xcode resolved, and
the Orbit version that the release script adds. A component or version that the file does not name
fails the check, so that its license text is added before a release.
"""

from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NOTICES = ROOT / "THIRD_PARTY_NOTICES.md"
TARGETS = ("aarch64-apple-darwin", "x86_64-apple-darwin")
PACKAGE_RESOLVED = ROOT / "Deck.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
RELEASE_SCRIPT = ROOT / "scripts/release/package.sh"

CRATE_ROW = re.compile(r"^\| \[`([^`]+)`\]\([^)]*\) \| ([^ |]+) \|", re.MULTILINE)
TREE_LINE = re.compile(r"^(\S+) v(\S+)( \(proc-macro\))?( \(\*\))?$")


def crates_in_build() -> set[tuple[str, str]]:
    crates: set[tuple[str, str]] = set()
    for target in TARGETS:
        tree = subprocess.run(
            ["cargo", "tree", "--locked", "-p", "deckclip", "--target", target, "-e", "normal,build", "--prefix", "none"],
            cwd=ROOT / "deckclip", check=True, capture_output=True, text=True,
        ).stdout
        for line in tree.splitlines():
            # the workspace's own crates end with their path in parentheses and do not match
            match = TREE_LINE.match(line.strip())
            if match:
                crates.add((match.group(1), match.group(2)))
    return crates


def main() -> None:
    text = NOTICES.read_text(encoding="utf-8")
    problems: list[str] = []

    built = crates_in_build()
    for name, version in sorted(built - set(CRATE_ROW.findall(text))):
        problems.append(f"Rust crate {name} {version}")

    for pin in json.loads(PACKAGE_RESOLVED.read_text(encoding="utf-8"))["pins"]:
        name = pin["location"].rstrip("/").removesuffix(".git").rsplit("/", 1)[-1]
        version = pin["state"].get("version") or pin["state"]["revision"]
        if not re.search(rf"^#+ {re.escape(name)} {re.escape(version)}$", text, re.MULTILINE):
            problems.append(f"Swift package {name} {version}")

    orbit = re.search(r"^readonly ORBIT_VERSION=(\S+)$", RELEASE_SCRIPT.read_text(encoding="utf-8"), re.MULTILINE)
    if orbit and f"Orbit {orbit.group(1)}" not in text:
        problems.append(f"Orbit {orbit.group(1)}")

    if problems:
        sys.exit("THIRD_PARTY_NOTICES.md does not name:\n  " + "\n  ".join(problems))
    print(f"THIRD_PARTY_NOTICES.md names the {len(built)} Rust crates of the build, the Swift packages and Orbit.")


if __name__ == "__main__":
    main()
