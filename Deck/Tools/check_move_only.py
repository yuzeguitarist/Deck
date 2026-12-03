#!/usr/bin/env python3
"""Verify that splitting or reorganizing Swift files only moved code.

Compares the multiset of code tokens in a set of files before and after a
refactor. Ignored: comments, whitespace, `import X`, access modifiers that a
move may need to widen (`private`, `fileprivate`, `private(set)`), the `extension Name` wrapper
lines that hold moved members, and braces. Every other token, including string
literals byte for byte, must appear the same number of times.

    check_move_only.py --git REV --before PATH... --after PATH...
    check_move_only.py --snapshot DIR --before PATH... --after PATH...
"""

import argparse
import collections
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from check_comment_only_changes import SwiftLexer  # noqa: E402

TOKEN = re.compile(r"[A-Za-z_][A-Za-z0-9_]*|\d[\w.]*|\S")
IGNORED = {"private", "fileprivate", "{", "}"}


def tokens(source):
    out = []
    for kind, text in SwiftLexer(source).tokens():
        if kind == "comment":
            continue
        if kind == "string":
            out.append(text)
            continue
        # Widening a setter (`private(set) var` -> `var`) is an access change, like `private`.
        text = re.sub(r"\b(?:file)?private\s*\(\s*set\s*\)", " ", text)
        for line in text.split("\n"):
            stripped = line.strip()
            if re.match(r"^(@preconcurrency\s+)?import\s+\w", stripped):
                continue
            if re.match(r"^(nonisolated\s+)?(private\s+|fileprivate\s+)?extension\s+[\w.]+\s*\{?$", stripped):
                continue
            out.extend(t for t in TOKEN.findall(line) if t not in IGNORED)
    return collections.Counter(out)


def read(path, args, before):
    if before and args.git:
        return subprocess.run(["git", "show", f"{args.git}:{path}"], check=True,
                              capture_output=True, text=True).stdout
    if before and args.snapshot:
        path = os.path.join(args.snapshot, path)
    with open(path, encoding="utf-8") as f:
        return f.read()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--git")
    ap.add_argument("--snapshot")
    ap.add_argument("--before", nargs="+", required=True)
    ap.add_argument("--after", nargs="+", required=True)
    args = ap.parse_args()

    before = collections.Counter()
    for path in args.before:
        before += tokens(read(path, args, True))
    after = collections.Counter()
    for path in args.after:
        after += tokens(read(path, args, False))

    removed = before - after
    added = after - before
    if not removed and not added:
        print(f"OK: {sum(before.values())} tokens, identical multiset")
        return 0
    for label, diff in (("missing after move", removed), ("new after move", added)):
        for token, count in diff.most_common(20):
            print(f"{label}: {token!r} x{count}")
    return 1


if __name__ == "__main__":
    sys.exit(main())
