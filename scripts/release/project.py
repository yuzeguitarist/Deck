#!/usr/bin/env python3
"""Values a release needs from Deck.xcodeproj.

    python3 scripts/release/project.py version    the Deck target's MARKETING_VERSION
    python3 scripts/release/project.py team       the team that signs Deck
"""

from pathlib import Path
import re
import sys


ROOT = Path(__file__).resolve().parents[2]
PROJECT = Path("Deck.xcodeproj/project.pbxproj")
BUNDLE_IDENTIFIER = "com.yuzeguitar.Deck"

# One entry of the XCBuildConfiguration section, from its identifier to the name that closes it.
CONFIGURATION = re.compile(
    r"^\t\t[0-9A-F]{24} /\* \w+ \*/ = \{\n\t\t\tisa = XCBuildConfiguration;\n.*?^\t\t\};\n", re.M | re.S)
VERSION = re.compile(r"^(\t+MARKETING_VERSION = )([\w.]+);$", re.M)


def is_app(configuration):
    return f"\tPRODUCT_BUNDLE_IDENTIFIER = {BUNDLE_IDENTIFIER};\n" in configuration


def setting(name, root=ROOT):
    """The value that the app target's configurations share."""
    text = (root / PROJECT).read_text(encoding="utf-8")
    values = {
        value
        for configuration in CONFIGURATION.findall(text) if is_app(configuration)
        for value in re.findall(rf"^\t+{name} = (.+);$", configuration, re.M)
    }
    if len(values) != 1:
        raise ValueError(f"{PROJECT}: the Deck target needs one {name}, found {sorted(values) or 'none'}")
    return values.pop()


def version(root=ROOT):
    return setting("MARKETING_VERSION", root)


def set_version(value, root=ROOT):
    path = root / PROJECT
    text = path.read_text(encoding="utf-8")
    path.write_text(CONFIGURATION.sub(
        lambda match: VERSION.sub(rf"\g<1>{value};", match[0]) if is_app(match[0]) else match[0], text), encoding="utf-8")
    if version(root) != value:
        raise ValueError(f"{PROJECT}: could not set MARKETING_VERSION to {value}")


def main(arguments):
    names = {"version": "MARKETING_VERSION", "team": "DEVELOPMENT_TEAM"}
    if len(arguments) != 1 or arguments[0] not in names:
        raise SystemExit(__doc__)
    print(setting(names[arguments[0]]))


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except ValueError as error:
        raise SystemExit(str(error))
