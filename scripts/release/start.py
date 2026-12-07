#!/usr/bin/env python3
"""Starts work on the next version.

    python3 scripts/release/start.py 1.4.8

Sets the version in Deck.xcodeproj and creates releases/<version>/ with empty notes in both languages.
"""

import sys

import notes
import project


EMPTY = {
    "en": "# \n\n### New\n\n### Improved\n\n### Fixed\n",
    "zh-cn": "# \n\n### 新增\n\n### 改进\n\n### 修复\n",
}


def start(version, root=project.ROOT):
    if not notes.VERSION.fullmatch(version):
        raise notes.Problem(f"not a version: {version}")
    current = project.version(root)
    if notes.number(version) <= notes.number(current):
        raise notes.Problem(f"{version} is not newer than {current}")
    folder = root / "releases" / version
    folder.mkdir(parents=True)
    for language, text in EMPTY.items():
        (folder / f"{language}.md").write_text(text, encoding="utf-8")
    project.set_version(version, root)
    return folder


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    try:
        print(f"Deck is now {sys.argv[1]}. Write its notes in {start(sys.argv[1]).relative_to(project.ROOT)}/.")
    except (notes.Problem, ValueError, FileExistsError) as error:
        raise SystemExit(str(error))
