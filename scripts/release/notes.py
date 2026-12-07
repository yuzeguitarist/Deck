#!/usr/bin/env python3
"""Release notes: releases/<version>/en.md and releases/<version>/zh-cn.md.

    python3 scripts/release/notes.py check              the notes agree with each other and with the changelogs
    python3 scripts/release/notes.py check --release    and the project's version is ready to be published
    python3 scripts/release/notes.py changelog          writes the project's version into both changelogs
    python3 scripts/release/notes.py title              title of the project's GitHub release
    python3 scripts/release/notes.py body               text of the project's GitHub release

Both files say the same thing, each in its own language:

    # Name of the release

    ### Section

    - **What changed**
      What it means for the reader.
"""

from pathlib import Path
import re
import sys

import project


REPOSITORY = "https://github.com/yuzeguitarist/Deck"
CJK = re.compile(r"[\u3000-\u303f\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af\uff00-\uffef]")
REFERENCE = re.compile(r"#\d+")
VERSION = re.compile(r"\d+\.\d+\.\d+")

# The website finds the entries of a changelog by this comment.
ENTRY = "<!-- release-changelog-bot:tag:"

# Deck and the website find the part in the reader's language by the comments in front of it.
LANGUAGES = {
    "en": {"changelog": "CHANGELOG.md", "heading": "Release Notes"},
    "zh-cn": {"changelog": "CHANGELOG_CN.md", "heading": "更新说明"},
}
LANGUAGE_MARK = "<!-- deck-notes:{} -->"

BANNER = f"""<p align="center">
  <a href="https://deckclip.app/download" rel="noopener noreferrer" target="_blank">
    <img width="1024" alt="Deck" src="{REPOSITORY}/raw/main/photos/Deck.webp" />
  </a>
</p>

---
"""


class Problem(Exception):
    pass


class Notes:
    """The notes of one version in one language."""

    def __init__(self, root, path):
        self.path = path
        self.sections = []  # (heading, [point, ...]), a point being its lines without the bullet
        self.comments = 0
        if not (root / path).is_file():
            raise Problem(f"{path}: missing")
        lines = (root / path).read_text(encoding="utf-8").splitlines()
        title = re.fullmatch(r"#(?: (.*))?", lines[0]) if lines else None
        if title is None:
            raise Problem(f"{path}:1: the first line is “# ” and the name of the release")
        self.name = (title[1] or "").strip()
        self.text = "\n".join(line.rstrip() if line.strip() == "" else line for line in lines[1:]).strip() + "\n"
        for number, line in enumerate(lines[1:], 2):
            self._read(number, line)

    def _read(self, number, line):
        where = f"{self.path}:{number}"
        if line.startswith("### "):
            self.sections.append((line[4:].strip(), []))
        elif line.startswith("- "):
            if not self.sections:
                raise Problem(f"{where}: a point needs a “### ” section above it")
            if not re.match(r"- \*\*[^*].*\*\*", line):
                raise Problem(f"{where}: a point starts with its title in bold")
            self.sections[-1][1].append([line[2:]])
        elif line.startswith("<!--"):
            self.comments += 1
        elif line.startswith("  ") and self.sections and self.sections[-1][1]:
            self.sections[-1][1][-1].append(line)
        elif line.strip():
            raise Problem(f"{where}: expected a section, a point or its indented text")


def read(root, version):
    """Both languages of a version, checked against each other."""
    folder = Path("releases") / version
    notes = {language: Notes(root, folder / f"{language}.md") for language in LANGUAGES}
    english, chinese = notes["en"], notes["zh-cn"]
    if english.name != chinese.name:
        raise Problem(f"{folder}: the release is named “{english.name}” and “{chinese.name}”")
    found = CJK.search(english.name + english.text)
    if found:
        raise Problem(f"{english.path}: has the Chinese character “{found[0]}”")
    if len(english.sections) != len(chinese.sections):
        raise Problem(f"{folder}: {len(english.sections)} sections in English, {len(chinese.sections)} in Chinese")
    for (heading, points), (_, translated) in zip(english.sections, chinese.sections):
        if len(points) != len(translated):
            raise Problem(f"{folder}: “{heading}” has {len(points)} points in English, {len(translated)} in Chinese")
        for point, translation in zip(points, translated):
            if not CJK.search("\n".join(translation)):
                raise Problem(f"{chinese.path}: not translated: {translation[0]}")
            if set(REFERENCE.findall("\n".join(point))) != set(REFERENCE.findall("\n".join(translation))):
                raise Problem(f"{folder}: the languages name different issues: {point[0]}")
    return notes


def check_ready(notes):
    """Whether nothing of a version's notes is still to be written."""
    for language in notes.values():
        if not language.name:
            raise Problem(f"{language.path}: the release has no name")
        if language.comments:
            raise Problem(f"{language.path}: still has a comment")
        empty = [heading for heading, points in language.sections if not points]
        if empty or not language.sections:
            raise Problem(f"{language.path}: no points" + (f" under “{empty[0]}”" if empty else ""))


def title(version, notes):
    return f"v{version} | {notes['en'].name}"


def body(version, notes):
    parts = [BANNER]
    for language in ("zh-cn", "en"):
        parts.append(f"{LANGUAGE_MARK.format(language)}\n## {LANGUAGES[language]['heading']} v{version}\n\n{notes[language].text}")
    return "\n".join(parts)


# Changelogs


def entry(version, notes, language):
    """A version's part of a changelog. The website takes its date from the GitHub release."""
    tag = f"v{version}"
    return (
        f"{ENTRY}{tag} -->\n"
        f"## {tag} — {title(version, notes)}\n\n"
        f"- **Tag:** `{tag}`\n\n"
        f"### Release notes\n\n{notes[language].text}\n"
        f"### Assets\n\n- [`Deck.dmg`]({REPOSITORY}/releases/download/{tag}/Deck.dmg)\n\n"
    )


def split_entries(text):
    """The text above the first entry, and each entry with its tag, newest first."""
    above, *entries = text.split(ENTRY)
    return above, [(part.split(" -->", 1)[0], ENTRY + part) for part in entries]


def number(version):
    return tuple(int(part) for part in version.split("."))


def with_entry(text, version, written):
    """A changelog with a version's entry written or replaced; the others stay as they are."""
    above, entries = split_entries(text)
    tag = f"v{version}"
    if any(listed == tag for listed, _ in entries):
        entries = [(listed, written if listed == tag else part) for listed, part in entries]
    else:
        newest = entries[0][0] if entries else ""
        if VERSION.fullmatch(newest[1:]) and number(newest[1:]) > number(version):
            raise Problem(f"{tag} is older than the changelog's newest entry, {newest}")
        entries.insert(0, (tag, written))
    return above + "".join(part for _, part in entries)


def versions(root):
    folder = root / "releases"
    names = [path.name for path in folder.iterdir() if path.is_dir()] if folder.is_dir() else []
    for name in names:
        if not VERSION.fullmatch(name):
            raise Problem(f"releases/{name}: not a version")
    return sorted(names, key=number)


def check(root, release):
    current = project.version(root)
    for version in versions(root):
        notes = read(root, version)
        listed = []
        for language, names in LANGUAGES.items():
            _, entries = split_entries((root / names["changelog"]).read_text(encoding="utf-8"))
            written = dict(entries).get(f"v{version}")
            listed.append(written is not None)
            if written is not None and written != entry(version, notes, language):
                raise Problem(f"{names['changelog']}: v{version} differs from {notes[language].path}; run notes.py changelog")
        if any(listed) != all(listed):
            raise Problem(f"v{version} is in one changelog only; run notes.py changelog")
        if release and version == current:
            check_ready(notes)
            if not all(listed):
                raise Problem(f"v{version} is not in the changelogs; run notes.py changelog")
    if release and current not in versions(root):
        raise Problem(f"releases/{current}: missing")


def write_changelogs(root):
    version = project.version(root)
    notes = read(root, version)
    check_ready(notes)
    for language, names in LANGUAGES.items():
        path = root / names["changelog"]
        path.write_text(with_entry(path.read_text(encoding="utf-8"), version, entry(version, notes, language)), encoding="utf-8")
        print(f"{names['changelog']}: v{version}")


def main(arguments, root=project.ROOT):
    if arguments in (["check"], ["check", "--release"]):
        check(root, release="--release" in arguments)
    elif arguments == ["changelog"]:
        write_changelogs(root)
    elif arguments in (["title"], ["body"]):
        version = project.version(root)
        notes = read(root, version)
        check_ready(notes)
        print({"title": title, "body": body}[arguments[0]](version, notes).rstrip("\n"))
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (Problem, ValueError) as error:
        raise SystemExit(str(error))
