#!/usr/bin/env python3
"""Write the English user guide in docs/guide as GitHub wiki pages.

    python3 scripts/build_wiki.py [--guide <docs/guide>] [--ref <git-ref>] <wiki checkout>

Replaces every page of the checkout. A page is named after its title, the sidebar follows nav.json.
"""

import argparse
import json
import re
import sys
from pathlib import Path

REPO = "https://github.com/yuzeguitarist/Deck"
GUIDE = Path(__file__).resolve().parents[1] / "docs" / "guide"
FRONT = re.compile(r"\A---\n(.*?)\n---\n+", re.S)
LINK = re.compile(r"(\]\()([^)\s]+)(\))")
FENCE = re.compile(r"(^ *```.*?^ *```)", re.S | re.M)


def read(pages_dir, page_id):
    text = (pages_dir / f"{page_id}.md").read_text(encoding="utf-8")
    front = FRONT.match(text)
    title = re.search(r"^title:\s*(.+)$", front.group(1), re.M).group(1).strip().strip('"')
    return title, text[front.end():]


def wiki_link(target, page_id, names, guide, pages_dir, ref):
    if re.match(r"[a-z]+:|#", target):
        return target
    file, _, anchor = target.partition("#")
    path = (pages_dir / page_id).parent.joinpath(file).resolve()
    if path.suffix != ".md":
        return f"{REPO}/raw/{ref}/{path.relative_to(guide.parents[1]).as_posix()}"
    name = names[path.relative_to(pages_dir).with_suffix("").as_posix()]
    return f"{REPO}/wiki/{name}" + (f"#{anchor}" if anchor else "")


def build(wiki, guide=GUIDE, ref="main"):
    wiki = Path(wiki).resolve()
    guide = Path(guide).resolve()
    pages_dir = guide / "en"
    if not (wiki / ".git").exists():
        sys.exit(f"{wiki} is not a checkout of the wiki")
    sections = json.loads((guide / "nav.json").read_text(encoding="utf-8"))["sections"]
    pages = {page_id: read(pages_dir, page_id) for section in sections for page_id in section["pages"]}
    names = {page_id: "Home" if page_id == "index" else re.sub(r"[^A-Za-z0-9]+", "-", title).strip("-")
             for page_id, (title, _) in pages.items()}
    if len({name.lower() for name in names.values()}) < len(names):
        sys.exit("two pages have the same name")

    files = {}
    for page_id, (_, body) in pages.items():
        # Every second part is a code block.
        parts = FENCE.split(body)
        parts[::2] = [
            LINK.sub(lambda m: m[1] + wiki_link(m[2], page_id, names, guide, pages_dir, ref) + m[3], part)
            for part in parts[::2]
        ]
        files[f"{names[page_id]}.md"] = "".join(parts)
    files["_Sidebar.md"] = "\n".join(
        f"**{section['title']['en']}**\n\n"
        + "".join(f"- [{pages[page_id][0]}]({REPO}/wiki/{names[page_id]})\n" for page_id in section["pages"])
        for section in sections
    )
    files["_Footer.md"] = (
        f"Generated from [docs/guide]({REPO}/tree/{ref}/docs/guide). "
        "Also at [deckclip.app/docs](https://deckclip.app/docs) and in "
        "[Simplified Chinese](https://deckclip.app/zh-cn/docs).\n"
    )

    for path in wiki.rglob("*"):
        if path.is_file() and ".git" not in path.relative_to(wiki).parts:
            path.unlink()
    for name, text in files.items():
        (wiki / name).write_text(text, encoding="utf-8")
    print(f"build_wiki: {len(pages)} pages (ref {ref})")


def main(argv=None):
    parser = argparse.ArgumentParser(description="Write the English user guide in docs/guide as GitHub wiki pages.")
    parser.add_argument("--guide", type=Path, default=GUIDE, help="Path to docs/guide (defaults to this repository's)")
    parser.add_argument("--ref", default="main", help="Git ref used in asset and footer links (default: main)")
    parser.add_argument("wiki", type=Path, help="Path to a checkout of the wiki repository")
    args = parser.parse_args(argv)
    build(args.wiki, guide=args.guide, ref=args.ref)


if __name__ == "__main__":
    main()
