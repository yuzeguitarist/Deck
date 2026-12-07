"""Adapt CueFlip's audited ivar-label selection to source-owned Deck Swift classes.

Use Apple's decoder for chained fixups and relative method lists. Exclude labels
shared with selectors, properties, foreign ivars, or their string-pool suffixes.
Class names and method selectors are never rewritten.
"""

import re
import subprocess


def parse_ivar_labels(metadata, fields):
    owner, kind = None, None
    candidates, reserved = set(), set()
    expected = decoded = 0
    for line in metadata.splitlines():
        if line.startswith("Contents of "):
            owner, kind = None, None
        header = re.match(r"^        (baseMethods|baseProtocols|ivars|weakIvarLayout|baseProperties)\s", line)
        if header:
            kind = header[1]
        count = re.match(r"^            count\s+(\d+)\s*$", line)
        if count and kind == "ivars" and owner:
            expected += int(count[1])
        if kind == "ivars" and owner and re.match(r"^            name\s+0x0\s*$", line):
            decoded += 1  # unnamed Swift actor storage
        name = re.match(r"^( +)name\s+0x[0-9a-fA-F]+\s+(\S+)\s*$", line)
        if name:
            indent, value = len(name[1]), name[2]
            if indent == 8:
                owner, kind = bool(re.match(r"^_TtG?C+4Deck", value)), None
                reserved.add(value)
            elif kind == "ivars" and owner:
                decoded += 1
                base = value.removeprefix("$__lazy_storage_$_").lstrip("_")
                (candidates if base in fields else reserved).add(value)
            else:
                reserved.add(value)
        selector = re.match(r"^    0x[0-9a-fA-F]+\s+(\S+)\s*$", line)
        if selector:
            reserved.add(selector[1])
    if expected != decoded:
        raise ValueError("incomplete Swift ivar decoding; refusing to write")
    # Lexical suffix exclusion is deliberately conservative across architectures.
    # It also protects overlapping strings when Apple coalesces suffix storage.
    return {name for name in candidates
            if not any(name.endswith(other) or other.endswith(name) for other in reserved)}


def ivar_labels(path, fields):
    result = subprocess.run(["/usr/bin/otool", "-arch", "all", "-ov", str(path)],
                            check=True, capture_output=True, text=True, errors="replace")
    return parse_ivar_labels(result.stdout, fields)
