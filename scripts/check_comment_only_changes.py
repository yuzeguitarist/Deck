#!/usr/bin/env python3
"""Verify that edits to Swift/ObjC/C/Metal sources touched comments only.

Each file is reduced to its code tokens (comments removed, whitespace
normalized, string literals kept byte-for-byte) and compared with a baseline.

    check_comment_only_changes.py --snapshot DIR FILE...   baseline = DIR/<relative path>
    check_comment_only_changes.py --git REV FILE...         baseline = `git show REV:<path>`
    check_comment_only_changes.py --han FILE...             list comments that still contain CJK

Exit status is non-zero when any file's code differs from its baseline.
"""

import argparse
import os
import re
import subprocess
import sys

HAN = re.compile(r"[㐀-鿿豈-﫿　-〿＀-￯]")


def _skip_c_string(src, i, quote):
    j = i + 1
    while j < len(src):
        ch = src[j]
        if ch == "\\":
            j += 2
            continue
        if ch == quote or ch == "\n" and quote == "'":
            return j + 1
        j += 1
    return j


class SwiftLexer:
    """Splits Swift source into code, comment and string-literal spans."""

    def __init__(self, src):
        self.src = src
        self.n = len(src)

    def tokens(self):
        out = []
        self._code(0, out, stop_at_paren=False)
        return out

    def _code(self, i, out, stop_at_paren):
        src, n = self.src, self.n
        depth = 0
        start = i
        while i < n:
            if src.startswith("//", i):
                out.append(("code", src[start:i]))
                j = src.find("\n", i)
                j = n if j == -1 else j
                out.append(("comment", src[i:j]))
                i = start = j
                continue
            if src.startswith("/*", i):
                out.append(("code", src[start:i]))
                j, nest = i + 2, 1
                while j < n and nest:
                    if src.startswith("/*", j):
                        nest += 1
                        j += 2
                    elif src.startswith("*/", j):
                        nest -= 1
                        j += 2
                    else:
                        j += 1
                out.append(("comment", src[i:j]))
                i = start = j
                continue
            m = re.match(r'(#*)("""|")', src[i:i + 64]) if src[i] in '#"' else None
            if m:
                out.append(("code", src[start:i]))
                end = self._string(i, len(m.group(1)), m.group(2) == '"""')
                out.append(("string", src[i:end]))
                i = start = end
                continue
            if stop_at_paren:
                if src[i] == "(":
                    depth += 1
                elif src[i] == ")":
                    if depth == 0:
                        out.append(("code", src[start:i]))
                        return i
                    depth -= 1
            i += 1
        out.append(("code", src[start:i]))
        return i

    def _string(self, i, hashes, multiline):
        src, n = self.src, self.n
        opener = '"""' if multiline else '"'
        closer = opener + "#" * hashes
        escape = "\\" + "#" * hashes
        j = i + hashes + len(opener)
        while j < n:
            if src.startswith(closer, j):
                return j + len(closer)
            if src.startswith(escape, j):
                k = j + len(escape)
                if k < n and src[k] == "(":
                    nested = []
                    j = self._code(k + 1, nested, stop_at_paren=True) + 1
                    continue
                j = k + 1
                continue
            if not multiline and src[j] == "\n":
                return j
            j += 1
        return n


def c_tokens(src):
    out, i, start, n = [], 0, 0, len(src)
    while i < n:
        if src.startswith("//", i):
            out.append(("code", src[start:i]))
            j = src.find("\n", i)
            j = n if j == -1 else j
            out.append(("comment", src[i:j]))
            i = start = j
        elif src.startswith("/*", i):
            out.append(("code", src[start:i]))
            j = src.find("*/", i + 2)
            j = n if j == -1 else j + 2
            out.append(("comment", src[i:j]))
            i = start = j
        elif src[i] in "\"'":
            out.append(("code", src[start:i]))
            j = _skip_c_string(src, i, src[i])
            out.append(("string", src[i:j]))
            i = start = j
        else:
            i += 1
    out.append(("code", src[start:i]))
    return out


def tokens_for(path, src):
    return SwiftLexer(src).tokens() if path.endswith(".swift") else c_tokens(src)


def code_signature(path, src):
    parts = []
    for kind, text in tokens_for(path, src):
        if kind == "comment":
            parts.append(" ")
        elif kind == "string":
            parts.append("\x00" + text + "\x00")
        else:
            parts.append(text)
    joined = "".join(parts)
    pieces = joined.split("\x00")
    for k in range(0, len(pieces), 2):
        code = re.sub(r"[ \t]+", " ", pieces[k])
        code = re.sub(r" ?\n ?", "\n", code)
        pieces[k] = re.sub(r"\n+", "\n", code)
    return "\x00".join(pieces).strip()


def baseline(path, args):
    if args.snapshot:
        with open(os.path.join(args.snapshot, path), encoding="utf-8") as f:
            return f.read()
    return subprocess.run(["git", "show", f"{args.git}:{path}"], check=True,
                          capture_output=True, text=True).stdout


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--snapshot")
    ap.add_argument("--git")
    ap.add_argument("--han", action="store_true")
    ap.add_argument("files", nargs="+")
    args = ap.parse_args()

    failed = False
    for path in args.files:
        with open(path, encoding="utf-8") as f:
            current = f.read()
        if args.han:
            line_of = lambda off: current.count("\n", 0, off) + 1
            offset = 0
            for kind, text in tokens_for(path, current):
                if kind == "comment" and HAN.search(text):
                    print(f"{path}:{line_of(offset)}: {text.strip()[:100]}")
                    failed = True
                offset += len(text)
            continue
        before = baseline(path, args)
        a, b = code_signature(path, before), code_signature(path, current)
        if a != b:
            failed = True
            al, bl = a.split("\n"), b.split("\n")
            for idx, (x, y) in enumerate(zip(al, bl)):
                if x != y:
                    print(f"CODE CHANGED {path}: first difference near code line {idx + 1}")
                    print(f"  before: {x[:160]!r}")
                    print(f"  after:  {y[:160]!r}")
                    break
            else:
                print(f"CODE CHANGED {path}: code length {len(al)} -> {len(bl)} lines")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
