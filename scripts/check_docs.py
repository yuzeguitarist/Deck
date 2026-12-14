#!/usr/bin/env python3
"""Check the user guide in docs/guide.

Every page listed in nav.json must exist in every language, with a title and a description
in its front matter. Every Markdown file must be listed. Headings start at ## and do not
skip levels; there is no raw HTML; relative links point at files that exist; Chinese pages
keep a space between Chinese and Latin letters or digits. Exits 1 and lists the problems.
"""

import json
import re
import sys
from pathlib import Path

GUIDE = Path(__file__).resolve().parents[1] / "docs" / "guide"
PAGE_ID = re.compile(r"^[a-z0-9]+(-[a-z0-9]+)*(/[a-z0-9]+(-[a-z0-9]+)*)*$")
FRONT = re.compile(r"\A---\n(.*?)\n---\n", re.S)
HEADING = re.compile(r"^(#{1,6})\s")
LINK = re.compile(r"!?\[[^\]]*\]\(([^)\s]+)\)")
HTML = re.compile(r"<(?:[a-zA-Z][a-zA-Z0-9-]*)(?:\s[^>]*)?/?>")
CJK = r"[㐀-䶿一-鿿]"
TIGHT = re.compile(rf"{CJK}[A-Za-z0-9]|[A-Za-z0-9]{CJK}")

problems = []


def report(path, line, message, guide=None):
    root = (guide or GUIDE).parent.parent
    problems.append(f"{path.relative_to(root)}:{line}  {message}")


def front_matter(path, text, guide=None):
    m = FRONT.match(text)
    if not m:
        report(path, 1, "no front matter (--- title / description ---)", guide)
        return {}, 0
    fields = {}
    for line in m.group(1).splitlines():
        key, _, value = line.partition(":")
        fields[key.strip()] = value.strip().strip('"')
    for key in ("title", "description"):
        if not fields.get(key):
            report(path, 1, f"front matter has no {key}", guide)
    return fields, m.group(0).count("\n")


def prose_lines(text, start):
    """The body's lines outside fenced code, numbered, with inline code and link targets removed."""
    fenced = False
    for n, line in enumerate(text.splitlines()[start:], start + 1):
        if line.lstrip().startswith("```"):
            fenced = not fenced
            continue
        if not fenced:
            yield n, re.sub(r"`[^`]*`", "``", line)


def check_page(lang, page_id, path, guide=None):
    text = path.read_text(encoding="utf-8")
    _, start = front_matter(path, text, guide)
    level = 1
    for n, line in prose_lines(text, start):
        h = HEADING.match(line)
        if h:
            depth = len(h.group(1))
            if depth == 1:
                report(path, n, "no # heading: the title comes from the front matter", guide)
            elif depth > level + 1:
                report(path, n, f"heading skips from level {level} to {depth}", guide)
            level = depth
        if HTML.search(line):
            report(path, n, "raw HTML", guide)
        for target in LINK.findall(line):
            if re.match(r"^[a-z]+:|^#", target):
                continue
            file = target.split("#", 1)[0]
            if not (path.parent / file).resolve().exists():
                report(path, n, f"link to a missing file: {target}", guide)
        if lang == "zh-cn":
            plain = LINK.sub(lambda m: m.group(0).split("](")[0], line)
            if TIGHT.search(plain):
                report(path, n, "no space between Chinese and Latin text: " + TIGHT.search(plain).group(0), guide)


def check_guide(guide=GUIDE):
    problems.clear()
    guide = Path(guide).resolve()
    nav = json.loads((guide / "nav.json").read_text(encoding="utf-8"))
    langs = nav["languages"]
    listed = []
    for section in nav["sections"]:
        for lang in langs:
            if not section["title"].get(lang):
                problems.append(f"nav.json  section {section['id']} has no {lang} title")
        listed += section["pages"]
    for page_id in listed:
        if not PAGE_ID.match(page_id):
            problems.append(f"nav.json  {page_id}: lowercase words joined by hyphens, folders by /")
        if listed.count(page_id) > 1:
            problems.append(f"nav.json  {page_id} is listed more than once")
    for lang in langs:
        for page_id in dict.fromkeys(listed):
            path = guide / lang / f"{page_id}.md"
            if not path.exists():
                problems.append(f"docs/guide/{lang}/{page_id}.md  listed in nav.json but missing")
                continue
            check_page(lang, page_id, path, guide)
        for path in sorted((guide / lang).rglob("*.md")):
            page_id = path.relative_to(guide / lang).with_suffix("").as_posix()
            if page_id not in listed:
                report(path, 1, "not listed in nav.json", guide)
    return list(problems), len(listed), len(langs)


def main():
    if len(sys.argv) > 2:
        sys.exit("usage: python3 scripts/check_docs.py [docs/guide]")
    guide = Path(sys.argv[1]) if len(sys.argv) == 2 else GUIDE
    found, pages, langs = check_guide(guide)
    if found:
        print("\n".join(found))
        print(f"\ncheck_docs: {len(found)} problem(s)")
        sys.exit(1)
    print(f"check_docs: {pages} pages in {langs} languages, no problems")


if __name__ == "__main__":
    main()
