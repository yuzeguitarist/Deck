#!/usr/bin/env python3
"""Take what CodeQL finds in the code of other projects out of its results, before they are uploaded.

The C code in DeckSync/Sources/DeckPQ/upstream stays exactly as its projects have it: the check in that folder compares
every file with the named commits. Our wrappers in DeckSync/Sources/DeckPQ/src compile it in through #include, so
CodeQL reads it as part of them. What it finds there cannot be fixed here and goes to those projects.

Usage: codeql_results.py <folder with .sarif files> [language]
"""

import json
from pathlib import Path
import sys
from urllib.parse import unquote

OTHER_PROJECTS = "/DeckSync/Sources/DeckPQ/upstream/"


def is_ours(result):
    """Whether a result is in code of this repository. One without a place stays."""
    for location in result.get("locations", [])[:1]:
        uri = location.get("physicalLocation", {}).get("artifactLocation", {}).get("uri", "")
        return OTHER_PROJECTS not in "/" + uri
    return True


def leave_out(sarif):
    """The SARIF log without the results in code of other projects."""
    for run in sarif.get("runs", []):
        run["results"] = [result for result in run.get("results", []) if is_ours(result)]
    return sarif


def extracted_swift_files(sarif):
    # The SARIF artifact list on main also contains files CodeQL expected but failed to extract.
    return {
        unquote(location["physicalLocation"]["artifactLocation"]["uri"])
        for run in sarif["runs"]
        for invocation in run.get("invocations", [])
        for notice in invocation.get("toolExecutionNotifications", [])
        if notice.get("descriptor", {}).get("id") == "swift/diagnostics/successfully-extracted-files"
        for location in notice.get("locations", [])
    }


def main(folder, language=None):
    extracted = set()
    paths = sorted(Path(folder).glob("*.sarif"))
    if not paths:
        sys.exit(f"no .sarif file in {folder}")
    for path in paths:
        report = leave_out(json.loads(path.read_text()))
        if language == "swift":
            extracted.update(extracted_swift_files(report))
        path.write_text(json.dumps(report))
    if language == "swift":
        expected = {
            str(path) for root in ("Deck", "DeckPluginRunner", "DeckSync/Sources")
            for path in Path(root).rglob("*.swift")
        }
        missing = expected - extracted
        print(f"Swift extraction covered {len(expected) - len(missing)}/{len(expected)} production sources.")
        if not expected or missing:
            sys.exit(f"Incomplete Swift extraction. First missing files: {sorted(missing)[:10]}")


if __name__ == "__main__":
    main(*sys.argv[1:])
