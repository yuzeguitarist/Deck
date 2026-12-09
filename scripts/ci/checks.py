#!/usr/bin/env python3
"""Decide which checks of .github/workflows/ci.yml a change needs.

A check runs when the change touches one of its inputs. Its job checks out its inputs and nothing else, so it cannot
read a file that does not start it, and a check that is skipped would have seen what it saw before the change.
"""

from functools import lru_cache
import hashlib
import json
import os
import re
import subprocess

# Paths from the root of the repository. A folder ends with "/", "*" stands for a part of a name, "**/" for any folder.
SYNC_ENGINE = ["DeckSync/Package.swift", "DeckSync/Sources/"]
APP = ["Config/", "Deck.xcodeproj/", "Deck/", "scripts/release-protection/protect_release.sh", *SYNC_ENGINE]
DECKCLIP = [
    "DeckTests/Unit/CLI/Fixtures/handshake.json", "deckclip/Cargo.lock", "deckclip/Cargo.toml", "deckclip/deckclip/",
    "deckclip/deckclip-core/", "deckclip/deckclip-protocol/", "deckclip/rust-toolchain.toml",
]
INPUT_LAYOUT = ["deckclip/deckclip/src/commands/chat/input_layout*.rs"]

EVERYTHING = ["**/*"]

# The inputs of each check, which is named after its job.
CHECKS = {
    "choice-of-checks": EVERYTHING,
    "source-layout": ["DEVELOPMENT.md", "Deck/", "DeckTests/Unit/", "scripts/check_layout.py"],
    "release-notes": ["CHANGELOG*.md", "Deck.xcodeproj/project.pbxproj", "releases/", "scripts/release/"],
    "workflow-lint": [".github/actionlint.yaml", ".github/workflows/"],
    "workers": ["workers/"],
    "proofs": ["verification/Invariants.lean", "verification/lean-toolchain"],
    "dependency-review": EVERYTHING,
    "dependency-advisories": [
        "**/Cargo.lock", "**/Package.resolved", "**/npm-shrinkwrap.json", "**/package-lock.json", "**/requirements.txt",
        "Deck/ThirdParty/sqlite-vec/sqlite-vec.h", "scripts/dependency_audit.sh",
    ],
    "app": APP,
    "storage-and-settings": APP,
    "chat-window": APP,
    "sync-with-app": APP,
    "deckclip-with-app": APP + DECKCLIP + ["DeckTests/Integration/CLI/"],
    "unit-tests": ["Config/", "Deck.xcodeproj/", "Deck/", "DeckTests/Unit/", *SYNC_ENGINE],
    "ai-providers": ["Deck/Core/AI/", "Deck/Features/AI/", "DeckTests/Integration/AIProviders/", "DeckTests/Integration/Agents/"],
    "sync-engine": SYNC_ENGINE + ["DeckSync/Tests/"],
    "sync-models": ["DeckSync/Spec/"],
    "sync-upstream": ["DeckSync/Sources/DeckPQ/upstream/"],
    "swift-fuzz": ["Deck/Core/Support/", "Deck/Core/Text/", "verification/fuzz-finding.sh", "verification/swift-fuzz/"],
    "rust-formatting": DECKCLIP,
    "rust-clippy": DECKCLIP,
    "rust-build": DECKCLIP,
    "rust-tests": DECKCLIP,
    "deckclip-fuzz": INPUT_LAYOUT + ["deckclip/Cargo.toml", "deckclip/fuzz/", "verification/fuzz-finding.sh"],
    "deckclip-mutants": INPUT_LAYOUT + ["deckclip/Cargo.lock", "deckclip/deckclip/Cargo.toml", "verification/mutants.sh"],
}

# These run the app that the check "app" builds.
NEED_APP = {"storage-and-settings", "chat-window", "sync-with-app", "deckclip-with-app"}

# This compares two commits, so it only runs for a change.
NEEDS_CHANGE = "dependency-review"

# Checks with inputs of the app, the deckclip in it or the engine that "Check that the tests ran" in release.yml does
# not look for. For every other one, the last commit up to the released one that ran it has to have passed it.
RELEASE_EXEMPT = {
    "choice-of-checks",  # It tests the choice of checks, not the app.
    "dependency-review",  # It judges the dependencies that one change adds, not a commit.
    "dependency-advisories",  # Its result changes with the advisories published each day, not with the commit.
    # On main it also runs each night for hours with random inputs, under the same name as its runs with a fixed seed,
    # so the result that a release reads by that name changes with the run it finds, not with the commit.
    "swift-fuzz",
    "deckclip-fuzz",  # As swift-fuzz, and its runs started by hand use random inputs too.
}

# What decides how the checks run is an input of every check.
MACHINERY = [".github/workflows/ci.yml", "scripts/ci/"]

# The other files. docs.yml checks docs/, git-hygiene.yml every file.
UNUSED = [
    "*.md", ".githooks/", ".github/FUNDING.yml", ".github/ISSUE_TEMPLATE/", ".gitignore", ".gitleaks.toml",
    "DeckSync/README.md", "benchmarks/", "deckclip/scripts/", "docs/", "legal/", "llms*.txt", "photos/", "press/",
    "scripts/*", "scripts/press-kit/", "scripts/release-protection/", "verification/README.md",
]

# The schedule in ci.yml that fuzzes for hours. The other one runs every check.
LONG_FUZZ = "0 17 * * *"


def matches(pattern, path):
    """Whether the path is what the pattern stands for."""
    folder, rest = ("(?:.+/)?", pattern[3:]) if pattern.startswith("**/") else ("", pattern)
    name = "[^/]*".join(map(re.escape, rest.split("*")))
    return re.fullmatch(folder + name + (".+" if rest.endswith("/") else "(?:/.+)?"), path) is not None


def sparse(pattern):
    """The pattern as Git's sparse checkout takes it, where a leading slash stands for the root of the repository."""
    return pattern if pattern.startswith("**/") else "/" + pattern


@lru_cache(maxsize=None)
def is_input(check, path):
    return any(matches(pattern, path) for pattern in CHECKS[check] + MACHINERY)


def select(paths):
    """The checks that a change to these paths needs, each with the paths it is needed for."""
    needed = {check: [path for path in paths if is_input(check, path)] for check in CHECKS}
    needed["app"] = needed["app"] or [path for check in NEED_APP for path in needed[check]]
    return {check: found for check, found in needed.items() if found}


def git(*arguments):
    return subprocess.run(["git", *arguments], check=True, capture_output=True, text=True).stdout


def changed_paths(event, base):
    """The paths that differ from the commit the change is compared with, or None without such a commit."""
    if event == "pull_request":
        # GitHub checks out the pull request merged into its base.
        if len(git("rev-list", "--parents", "--max-count=1", "HEAD").split()) != 3:
            return None
        base = "HEAD^1"
    elif not base.strip("0"):
        return None
    else:
        try:
            git("fetch", "--no-tags", "--depth=1", "--filter=blob:none", "origin", base)
        except subprocess.CalledProcessError:
            return None
    return git("diff", "--name-only", "--no-renames", "-z", base, "HEAD").split("\0")[:-1]


def choose(event, base, request):
    """The checks to run, each with the reason, and what they were chosen by."""
    if event == "schedule" and request == LONG_FUZZ:
        return dict.fromkeys(("swift-fuzz", "deckclip-fuzz"), "requested"), "The long fuzz run."
    if event in ("schedule", "workflow_dispatch"):
        wanted = {request} if request in CHECKS else CHECKS.keys() - {NEEDS_CHANGE}
        wanted |= {"app"} if wanted & NEED_APP else set()
        return dict.fromkeys(sorted(wanted), "requested"), "Requested by hand or by the schedule."
    paths = changed_paths(event, base)
    if paths is None:
        return dict.fromkeys(CHECKS, "nothing to compare with"), "There is no earlier commit to compare with."
    reasons = {
        check: f"`{found[0]}`" + (f" and {len(found) - 1} more" if len(found) > 1 else "")
        for check, found in select(paths).items()
    }
    return reasons, f"{len(paths)} changed files."


def app_key():
    """Stands for the content of everything the app is built from and for how ci.yml builds it."""
    patterns = [*CHECKS["app"], ".github/workflows/ci.yml"]
    entries = git("ls-tree", "-r", "-z", "HEAD").split("\0")[:-1]
    inputs = [entry for entry in entries if any(matches(pattern, entry.split("\t", 1)[1]) for pattern in patterns)]
    return hashlib.sha256("\0".join(inputs).encode()).hexdigest()


def main():
    reasons, chosen_by = choose(*(os.environ.get(name, "") for name in ("EVENT", "BASE", "REQUEST")))
    table = [f"| {check} | {reasons.get(check, '')} |" for check in CHECKS]
    summary = [f"{chosen_by} {len(reasons)} of {len(CHECKS)} checks run.", "", "| Check | Runs because of |", "| --- | --- |", *table]
    print("\n".join(summary))
    outputs = {
        "checks": json.dumps(list(reasons)),
        "inputs": json.dumps({check: "\n".join(map(sparse, patterns)) for check, patterns in CHECKS.items()}),
        "app-key": app_key(),
    }
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as file:
        file.writelines(f"{name}={value}\n" for name, value in outputs.items())
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as file:
        file.write("\n".join(summary) + "\n")


if __name__ == "__main__":
    main()
