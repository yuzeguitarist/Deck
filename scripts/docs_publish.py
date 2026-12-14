#!/usr/bin/env python3
"""Release-coupled publishing for the user guide in docs/guide.

Development happens on `main`, where pull requests update code and `docs/guide/` together.
The website (deckclip.app/docs) and the GitHub wiki publish from `docs-live`, which tracks
the latest published release plus approved live-doc fixes, and advances atomically to each
new release tag when `announce-release.yml` runs.

To remain pushable with `GITHUB_TOKEN` (which has no `workflows` permission), commits pushed
to `docs-live` only ever modify `docs/guide/**` and `.docs-live.json`.

Commands:
    python3 scripts/docs_publish.py classify ...         Decide hold vs publish-now for a diff
    python3 scripts/docs_publish.py promote-live ...     Apply docs/guide/ diff onto docs-live
    python3 scripts/docs_publish.py promote-release ...  Advance docs-live to a release tag
    python3 scripts/docs_publish.py bootstrap ...        Initialize docs-live from main + guide ref
    python3 scripts/docs_publish.py status               Show unreleased guide changes on main
"""

import argparse
from dataclasses import dataclass, field
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

SCRIPT_DIR = Path(__file__).resolve().parent
ROOT = SCRIPT_DIR.parent
sys.path.insert(0, str(SCRIPT_DIR))
import check_docs  # noqa: E402

LIVE_BRANCH = "docs-live"
LIVE_METADATA_FILE = ".docs-live.json"
GUIDE_PREFIX = "docs/guide/"
COMMENT_MARKER = "<!-- deck-docs-delivery -->"

PUBLISH_NOW_LABELS = frozenset({"docs: publish now"})
NEXT_RELEASE_LABELS = frozenset({"docs: next release"})

LIVE_TRAILER_VALUES = frozenset({"live", "now", "publish-now", "immediate"})
NEXT_TRAILER_VALUES = frozenset({"next", "release", "hold", "next-release", "unreleased"})

# Paths whose changes ship in a Deck release rather than taking effect immediately on main.
SHIPPED_PATHS = (
    "Deck/",
    "DeckAgent/",
    "DeckPluginRunner/",
    "DeckSync/",
    "deckclip/",
    "Config/",
    "Deck.xcodeproj/",
    "releases/",
    "CHANGELOG.md",
    "CHANGELOG_CN.md",
)

BUNDLE_IDENTIFIER = "com.yuzeguitar.Deck"
PBX_CONFIG_RE = re.compile(
    r"^\t\t[0-9A-F]{24} /\* \w+ \*/ = \{\n\t\t\tisa = XCBuildConfiguration;\n.*?^\t\t\};\n",
    re.M | re.S,
)
MARKETING_VERSION_RE = re.compile(r"^\t+MARKETING_VERSION = ([\w.]+);$", re.M)
VERSION_RE = re.compile(r"^v?(\d+)\.(\d+)\.(\d+)$")
RELEASE_TAG_RE = re.compile(r"^v(\d+)\.(\d+)\.(\d+)$")
TRAILER_RE = re.compile(r"^\s*Docs-Release:\s*([A-Za-z0-9_-]+)\s*$", re.I | re.M)
ISSUE_REF_RE = re.compile(r"(?<![A-Za-z0-9_])#(\d+)\b")
BOLD_RE = re.compile(r"\*\*([^*\n]+)\*\*")
CJK_CHAR_RE = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff]")

UNRELEASED_BRANCH_RE = re.compile(
    r"(?:^|[/._-])(?:(?:guide|docs)[._-]?next|unreleased)(?:$|[/._-])",
    re.I,
)
UNRELEASED_TEXT_RE = re.compile(
    r"\b(?:"
    r"next\s+release|"
    r"unreleased|"
    r"upcoming\s+release|"
    r"waits?\s+for\s+(?:the\s+)?(?:next\s+)?release|"
    r"available\s+in\s+a\s+released\s+build|"
    r"before\s+(?:the\s+)?release|"
    r"hold\s+(?:until|for)\s+(?:the\s+)?release"
    r")\b",
    re.I,
)

BOT_NAME = "github-actions[bot]"
BOT_EMAIL = "41898282+github-actions[bot]@users.noreply.github.com"
PUSH_MAX_ATTEMPTS = 5


class PublishError(Exception):
    pass


@dataclass
class DryRunResult:
    applicable: bool
    changed_on_live: bool = False
    conflicts: list[str] = field(default_factory=list)
    check_problems: list[str] = field(default_factory=list)
    touched_files: list[str] = field(default_factory=list)


@dataclass
class Classification:
    decision: str  # "none" | "hold" | "publish-now" | "conflict" | "error"
    explicit: bool
    reasons: list[str]
    guide_files: list[str]
    live_ref: str | None
    live_source: str
    release_tag: str | None
    next_version: str | None
    dry_run: DryRunResult | None = None
    override_hint: str = ""

    def to_dict(self):
        return {
            "decision": self.decision,
            "explicit": self.explicit,
            "reasons": self.reasons,
            "guide_files": self.guide_files,
            "live_ref": self.live_ref,
            "live_source": self.live_source,
            "release_tag": self.release_tag,
            "next_version": self.next_version,
            "override_hint": self.override_hint,
            "dry_run": None if self.dry_run is None else {
                "applicable": self.dry_run.applicable,
                "changed_on_live": self.dry_run.changed_on_live,
                "conflicts": self.dry_run.conflicts,
                "check_problems": self.dry_run.check_problems,
                "touched_files": self.dry_run.touched_files,
            },
        }


def run_git(*args, cwd=ROOT, check=True, text=True, env=None):
    return subprocess.run(
        ["git", *args],
        cwd=cwd,
        check=check,
        capture_output=True,
        text=text,
        env=env,
    )


def git_stdout(*args, cwd=ROOT):
    return run_git(*args, cwd=cwd, check=True, text=True).stdout


def ref_exists(ref, cwd=ROOT):
    if not ref:
        return False
    return run_git("rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}", cwd=cwd, check=False).returncode == 0


def rev_parse(ref, cwd=ROOT):
    return git_stdout("rev-parse", "--verify", f"{ref}^{{commit}}", cwd=cwd).strip()


def git_show_bytes(ref, rel_path, cwd=ROOT):
    proc = run_git("cat-file", "-p", f"{ref}:{rel_path}", cwd=cwd, check=False, text=False)
    return proc.stdout if proc.returncode == 0 else None


def git_show_text(ref, rel_path, cwd=ROOT):
    data = git_show_bytes(ref, rel_path, cwd=cwd)
    if data is None:
        return None
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        return None


def parse_version(value):
    if not value:
        return None
    m = VERSION_RE.fullmatch(value.strip())
    if not m:
        return None
    return tuple(int(part) for part in m.groups())


def is_shipped_path(path):
    return any(path == prefix or (prefix.endswith("/") and path.startswith(prefix)) for prefix in SHIPPED_PATHS)


def is_guide_path(path):
    return path.startswith(GUIDE_PREFIX)


def read_live_metadata(cwd, ref):
    raw = git_show_text(ref, LIVE_METADATA_FILE, cwd=cwd) if ref and ref_exists(ref, cwd=cwd) else None
    if not raw:
        return {"release_tag": None, "promoted_tags": []}
    try:
        data = json.loads(raw)
    except json.JSONDecodeError:
        return {"release_tag": None, "promoted_tags": []}
    tag = data.get("release_tag") if isinstance(data.get("release_tag"), str) else None
    tags = [str(t) for t in data.get("promoted_tags", []) if isinstance(t, str)]
    if tag and tag not in tags:
        tags.append(tag)
    return {"release_tag": tag, "promoted_tags": tags}


def format_live_metadata(release_tag, promoted_tags):
    ordered = sorted(
        set(promoted_tags) | ({release_tag} if release_tag else set()),
        key=lambda t: parse_version(t) or (0, 0, 0),
    )
    return json.dumps({"release_tag": release_tag, "promoted_tags": ordered}, indent=2) + "\n"


def resolve_latest_release_tag(cwd=ROOT, explicit_tag=None):
    if explicit_tag:
        return explicit_tag.strip()
    out = git_stdout("tag", "--list", "v*", cwd=cwd)
    best = None
    best_num = None
    for tag in out.splitlines():
        m = RELEASE_TAG_RE.fullmatch(tag.strip())
        if not m:
            continue
        num = tuple(int(part) for part in m.groups())
        if best_num is None or num > best_num:
            best_num = num
            best = tag.strip()
    return best


def resolve_live_ref(cwd=ROOT, live_ref=None, release_tag=None, remote="origin", live_branch=LIVE_BRANCH):
    if live_ref and ref_exists(live_ref, cwd=cwd):
        return live_ref, "docs-live"
    for candidate in (f"refs/remotes/{remote}/{live_branch}", f"refs/heads/{live_branch}"):
        if ref_exists(candidate, cwd=cwd):
            return candidate, "docs-live"
    if release_tag and ref_exists(release_tag, cwd=cwd):
        return release_tag, "release-tag"
    return None, "missing"


def marketing_version_at(cwd=ROOT, ref=None):
    if ref:
        text = git_show_text(ref, "Deck.xcodeproj/project.pbxproj", cwd=cwd)
    else:
        pbx = Path(cwd) / "Deck.xcodeproj/project.pbxproj"
        text = pbx.read_text(encoding="utf-8") if pbx.is_file() else None
    if not text:
        return None
    values = {
        value
        for block in PBX_CONFIG_RE.findall(text)
        if f"\tPRODUCT_BUNDLE_IDENTIFIER = {BUNDLE_IDENTIFIER};\n" in block
        for value in MARKETING_VERSION_RE.findall(block)
    }
    return values.pop() if len(values) == 1 else None


def unreleased_versions_at(cwd=ROOT, ref="HEAD", release_tag=None):
    rel_num = parse_version(release_tag)
    found = set()
    mv = marketing_version_at(cwd=cwd, ref=ref)
    if mv and parse_version(mv) and (rel_num is None or parse_version(mv) > rel_num):
        found.add(mv)
    proc = run_git("ls-tree", "-d", "--name-only", ref, "releases", cwd=cwd, check=False)
    if proc.returncode == 0:
        proc2 = run_git("ls-tree", "-d", "--name-only", f"{ref}:releases", cwd=cwd, check=False)
        if proc2.returncode == 0:
            for name in proc2.stdout.splitlines():
                name = name.strip()
                num = parse_version(name)
                if num and (rel_num is None or num > rel_num):
                    found.add(name)
    return sorted(found, key=lambda v: parse_version(v) or (0, 0, 0))


def changed_files_between(cwd, base_ref, head_ref):
    out = git_stdout("diff", "--name-only", "--no-renames", "-z", base_ref, head_ref, cwd=cwd)
    return [p for p in out.split("\0") if p]


def commit_messages_between(cwd, base_ref, head_ref):
    return git_stdout("log", "--format=%s%n%b%n", f"{base_ref}..{head_ref}", cwd=cwd)


def extract_trailers(text):
    modes = set()
    invalid = []
    for raw in TRAILER_RE.findall(text or ""):
        val = raw.strip().lower()
        if val in LIVE_TRAILER_VALUES:
            modes.add("live")
        elif val in NEXT_TRAILER_VALUES:
            modes.add("next")
        else:
            invalid.append(raw.strip())
    return modes, invalid


def extract_unreleased_code_refs(cwd, release_tag, *tip_refs):
    """Issue/PR numbers (#NNN) mentioned in shipped-code commits since release_tag."""
    if not release_tag or not ref_exists(release_tag, cwd=cwd):
        return set()
    refs = set()
    sep = "__DECK_COMMIT__"
    fsep = "__DECK_FILES__"
    seen_tips = set()
    for tip_ref in tip_refs:
        if not tip_ref or not ref_exists(tip_ref, cwd=cwd):
            continue
        tip_sha = rev_parse(tip_ref, cwd=cwd)
        if tip_sha in seen_tips:
            continue
        seen_tips.add(tip_sha)
        if run_git("merge-base", "--is-ancestor", tip_sha, release_tag, cwd=cwd, check=False).returncode == 0:
            continue
        for extra in (("--first-parent", "-m"), ("--no-merges",)):
            proc = run_git(
                "log",
                *extra,
                "--name-only",
                f"--format={sep}%n%s%n%b%n{fsep}",
                f"{release_tag}..{tip_sha}",
                cwd=cwd,
                check=False,
            )
            if proc.returncode != 0:
                continue
            for block in proc.stdout.split(f"{sep}\n")[1:]:
                msg, _, files_part = block.partition(f"{fsep}\n")
                files = [f.strip() for f in files_part.splitlines() if f.strip()]
                if any(is_shipped_path(f) for f in files):
                    refs.update(ISSUE_REF_RE.findall(msg))
    return refs


def _xcstrings_values(cwd, ref):
    proc = run_git("ls-tree", "-r", "--name-only", "-z", ref, cwd=cwd, check=False)
    if proc.returncode != 0:
        return set()
    values = set()
    for path in proc.stdout.split("\0"):
        if not path.endswith(".xcstrings"):
            continue
        raw = git_show_text(ref, path, cwd=cwd)
        if not raw:
            continue
        try:
            data = json.loads(raw)
        except json.JSONDecodeError:
            continue
        strings = data.get("strings")
        if not isinstance(strings, dict):
            continue
        for key, entry in strings.items():
            if isinstance(key, str):
                values.add(key.strip())
            if isinstance(entry, dict):
                locs = entry.get("localizations")
                if isinstance(locs, dict):
                    for lang in ("en", "zh-Hans"):
                        unit = locs.get(lang, {}).get("stringUnit", {})
                        val = unit.get("value")
                        if isinstance(val, str):
                            values.add(val.strip())
    return values


def _is_specific_ui_label(text):
    if not text or not (4 <= len(text) <= 60):
        return False
    if any(ch in text for ch in ("%", "{", "}", "\n", "\r", "\t")):
        return False
    cjk_count = len(CJK_CHAR_RE.findall(text))
    if cjk_count > 0:
        return cjk_count >= 3
    words = text.split()
    if len(words) >= 2:
        return True
    # Single Latin word: must be reasonably long and look like a proper UI label (capitalized or punctuation).
    return len(text) >= 8 and any(ch.isupper() or ch in ("…", "-") for ch in text)


def extract_unreleased_ui_strings(cwd, release_tag, *refs):
    if not release_tag or not ref_exists(release_tag, cwd=cwd):
        return set()
    old_values = _xcstrings_values(cwd, release_tag)
    new_values = set()
    seen = set()
    for ref in refs:
        if not ref or not ref_exists(ref, cwd=cwd):
            continue
        sha = rev_parse(ref, cwd=cwd)
        if sha in seen:
            continue
        seen.add(sha)
        new_values |= _xcstrings_values(cwd, sha)
    return {s for s in (new_values - old_values) if _is_specific_ui_label(s)}


def guide_diff_lines(cwd, base_ref, head_ref):
    diff_text = git_stdout("diff", "--unified=0", "--no-renames", base_ref, head_ref, "--", "docs/guide", cwd=cwd)
    added = []
    removed = []
    for line in diff_text.splitlines():
        if line.startswith("+++ ") or line.startswith("--- "):
            continue
        if line.startswith("+"):
            added.append(line[1:])
        elif line.startswith("-"):
            removed.append(line[1:])
    return added, removed


def newly_added_bold_terms(added_lines, removed_lines):
    def extract(lines):
        terms = set()
        for line in lines:
            for match in BOLD_RE.findall(line):
                cleaned = match.strip()
                if cleaned:
                    terms.add(cleaned)
                    if "›" in cleaned:
                        for part in cleaned.split("›"):
                            part = part.strip()
                            if part:
                                terms.add(part)
        return terms

    return extract(added_lines) - extract(removed_lines)


def nav_pages_at(cwd, ref):
    raw = git_show_text(ref, "docs/guide/nav.json", cwd=cwd)
    if not raw:
        return []
    try:
        nav = json.loads(raw)
    except json.JSONDecodeError:
        return []
    pages = []
    for section in nav.get("sections", []):
        pages.extend(section.get("pages", []))
    return pages


def _is_binary(data):
    if data is None:
        return False
    if b"\x00" in data:
        return True
    try:
        data.decode("utf-8")
        return False
    except UnicodeDecodeError:
        return True


def _apply_guide_diff_to_worktree(cwd, base_ref, head_ref, live_ref, worktree_path, live_label="docs-live"):
    """Apply only docs/guide/** changes from base_ref..head_ref onto worktree_path (checked out at live_ref)."""
    raw = git_stdout("diff", "--name-status", "--no-renames", "-z", base_ref, head_ref, "--", "docs/guide", cwd=cwd)
    tokens = [t for t in raw.split("\0") if t]
    pairs = [(tokens[i], tokens[i + 1]) for i in range(0, len(tokens), 2)]

    conflicts = []
    touched = []

    with tempfile.TemporaryDirectory(prefix="deck-merge-file-") as merge_tmp:
        merge_dir = Path(merge_tmp)
        for idx, (status, rel_path) in enumerate(pairs):
            if not is_guide_path(rel_path) or ".." in Path(rel_path).parts:
                continue
            touched.append(rel_path)
            target = worktree_path / rel_path
            base_bytes = git_show_bytes(base_ref, rel_path, cwd=cwd)
            head_bytes = git_show_bytes(head_ref, rel_path, cwd=cwd)
            live_bytes = git_show_bytes(live_ref, rel_path, cwd=cwd)

            if status == "A":
                if live_bytes is None:
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_bytes(head_bytes or b"")
                elif live_bytes == head_bytes:
                    pass
                else:
                    conflicts.append(f"`{rel_path}` already exists on `{live_label}` with different content")
            elif status == "D":
                if live_bytes is None:
                    pass
                elif live_bytes == base_bytes:
                    if target.exists():
                        target.unlink()
                        parent = target.parent
                        while parent != worktree_path and parent.exists() and not any(parent.iterdir()):
                            parent.rmdir()
                            parent = parent.parent
                else:
                    conflicts.append(f"`{rel_path}` differs on `{live_label}` and cannot be deleted automatically")
            else:
                if live_bytes is None:
                    conflicts.append(f"`{rel_path}` does not exist on `{live_label}` yet (unreleased page)")
                elif live_bytes == head_bytes:
                    pass
                elif live_bytes == base_bytes:
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_bytes(head_bytes or b"")
                elif _is_binary(base_bytes) or _is_binary(head_bytes) or _is_binary(live_bytes):
                    conflicts.append(f"`{rel_path}` is a binary asset that diverged from `{live_label}`")
                else:
                    ours_p = merge_dir / f"{idx}.ours"
                    base_p = merge_dir / f"{idx}.base"
                    theirs_p = merge_dir / f"{idx}.theirs"
                    ours_p.write_bytes(live_bytes)
                    base_p.write_bytes(base_bytes or b"")
                    theirs_p.write_bytes(head_bytes or b"")
                    proc = run_git(
                        "merge-file",
                        "-p",
                        str(ours_p),
                        str(base_p),
                        str(theirs_p),
                        cwd=cwd,
                        check=False,
                        text=False,
                    )
                    if proc.returncode == 0:
                        target.parent.mkdir(parents=True, exist_ok=True)
                        target.write_bytes(proc.stdout)
                    else:
                        conflicts.append(f"`{rel_path}` overlaps unreleased guide edits (3-way merge conflict)")

    if conflicts:
        return DryRunResult(applicable=False, conflicts=conflicts, touched_files=touched)

    guide_dir = worktree_path / "docs" / "guide"
    check_problems = []
    if (guide_dir / "nav.json").is_file():
        check_problems, _, _ = check_docs.check_guide(guide_dir)
    else:
        check_problems = [f"docs/guide/nav.json missing on {live_label}"]

    if check_problems:
        return DryRunResult(
            applicable=False,
            check_problems=check_problems,
            touched_files=touched,
        )

    status_out = git_stdout("status", "--porcelain", "--", "docs/guide", cwd=worktree_path).strip()
    return DryRunResult(
        applicable=True,
        changed_on_live=bool(status_out),
        touched_files=touched,
    )


def dry_run_apply(cwd, base_ref, head_ref, live_ref, live_label="docs-live"):
    if not live_ref or not ref_exists(live_ref, cwd=cwd):
        return DryRunResult(applicable=False, conflicts=[f"`{live_label}` baseline ref could not be resolved"])
    worktree = Path(tempfile.mkdtemp(prefix="deck-docs-dryrun-"))
    try:
        run_git("worktree", "add", "--detach", "--quiet", str(worktree), live_ref, cwd=cwd)
        return _apply_guide_diff_to_worktree(cwd, base_ref, head_ref, live_ref, worktree, live_label=live_label)
    finally:
        run_git("worktree", "remove", "--force", str(worktree), cwd=cwd, check=False)
        shutil.rmtree(worktree, ignore_errors=True)


def classify(
    *,
    cwd=ROOT,
    base_ref,
    head_ref="HEAD",
    target_ref=None,
    live_ref=None,
    release_tag=None,
    labels=(),
    pr_number=None,
    pr_title="",
    pr_body="",
    head_branch="",
):
    changed = changed_files_between(cwd, base_ref, head_ref)
    guide_files = [p for p in changed if is_guide_path(p)]

    resolved_tag = resolve_latest_release_tag(cwd=cwd, explicit_tag=release_tag)
    resolved_live, live_source = resolve_live_ref(cwd=cwd, live_ref=live_ref, release_tag=resolved_tag)
    unreleased_versions_set = set(unreleased_versions_at(cwd=cwd, ref=head_ref, release_tag=resolved_tag))
    if target_ref and ref_exists(target_ref, cwd=cwd):
        unreleased_versions_set.update(unreleased_versions_at(cwd=cwd, ref=target_ref, release_tag=resolved_tag))
    unreleased_versions = sorted(unreleased_versions_set, key=lambda v: parse_version(v) or (0, 0, 0))
    next_version = unreleased_versions[-1] if unreleased_versions else None

    if not guide_files:
        return Classification(
            decision="none",
            explicit=False,
            reasons=["No files under `docs/guide/` changed."],
            guide_files=[],
            live_ref=resolved_live,
            live_source=live_source,
            release_tag=resolved_tag,
            next_version=next_version,
        )

    label_set = {lbl.strip().lower() for lbl in labels if lbl.strip()}
    want_live_label = bool(label_set & PUBLISH_NOW_LABELS)
    want_next_label = bool(label_set & NEXT_RELEASE_LABELS)

    commit_msgs = commit_messages_between(cwd, base_ref, head_ref)
    trailer_modes, invalid_trailers = extract_trailers(commit_msgs)

    # Priority 0: invalid or conflicting explicit controls
    if want_live_label and want_next_label:
        return Classification(
            decision="error",
            explicit=True,
            reasons=["Both `docs: publish now` and `docs: next release` labels are set; keep only one."],
            guide_files=guide_files,
            live_ref=resolved_live,
            live_source=live_source,
            release_tag=resolved_tag,
            next_version=next_version,
        )
    if invalid_trailers:
        return Classification(
            decision="error",
            explicit=True,
            reasons=[f"Unrecognized `Docs-Release:` trailer value(s): {', '.join(invalid_trailers)}. Use `live` or `next`."],
            guide_files=guide_files,
            live_ref=resolved_live,
            live_source=live_source,
            release_tag=resolved_tag,
            next_version=next_version,
        )
    if not want_live_label and not want_next_label and len(trailer_modes) > 1:
        return Classification(
            decision="error",
            explicit=True,
            reasons=["Commits contain conflicting `Docs-Release:` trailers (`live` and `next`); set a PR label or align the trailers."],
            guide_files=guide_files,
            live_ref=resolved_live,
            live_source=live_source,
            release_tag=resolved_tag,
            next_version=next_version,
        )

    live_label = LIVE_BRANCH if live_source == "docs-live" else (resolved_tag or LIVE_BRANCH)
    dry_run = dry_run_apply(cwd, base_ref, head_ref, resolved_live, live_label=live_label)

    # Priority 1: explicit human/bot override via label or commit trailer
    if want_next_label or (not want_live_label and "next" in trailer_modes):
        reason = (
            "Marked with the `docs: next release` label."
            if want_next_label
            else "Marked with the `Docs-Release: next` commit trailer."
        )
        return Classification(
            decision="hold",
            explicit=True,
            reasons=[reason],
            guide_files=guide_files,
            live_ref=resolved_live,
            live_source=live_source,
            release_tag=resolved_tag,
            next_version=next_version,
            dry_run=dry_run,
            override_hint="Remove `docs: next release` or add `docs: publish now` if this should go live immediately.",
        )

    if want_live_label or "live" in trailer_modes:
        source_reason = (
            "Marked with the `docs: publish now` label."
            if want_live_label
            else "Marked with the `Docs-Release: live` commit trailer."
        )
        if not dry_run.applicable:
            reasons = [source_reason]
            if dry_run.conflicts:
                reasons.append("Cannot auto-apply cleanly to `" + live_label + "`: " + "; ".join(dry_run.conflicts[:5]))
            if dry_run.check_problems:
                reasons.append("Applying to `" + live_label + "` failed `check_docs.py`: " + "; ".join(dry_run.check_problems[:5]))
            return Classification(
                decision="conflict",
                explicit=True,
                reasons=reasons,
                guide_files=guide_files,
                live_ref=resolved_live,
                live_source=live_source,
                release_tag=resolved_tag,
                next_version=next_version,
                dry_run=dry_run,
                override_hint="Switch to `docs: next release` if this depends on unreleased docs, or resolve a backport PR targeting `docs-live` after merge.",
            )
        return Classification(
            decision="publish-now",
            explicit=True,
            reasons=[source_reason, f"Verified clean 3-way apply and `check_docs.py` on `{live_label}`."],
            guide_files=guide_files,
            live_ref=resolved_live,
            live_source=live_source,
            release_tag=resolved_tag,
            next_version=next_version,
            dry_run=dry_run,
            override_hint="Switch to `docs: next release` if these edits should wait for the next release.",
        )

    # Priority 2: Automatic multi-signal intelligence
    hold_reasons = []

    # Signal A: Shipped product code or release notes changed alongside docs
    shipped_touched = [p for p in changed if is_shipped_path(p)]
    if shipped_touched:
        sample = ", ".join(f"`{p}`" for p in shipped_touched[:4])
        extra = f" and {len(shipped_touched) - 4} more" if len(shipped_touched) > 4 else ""
        hold_reasons.append(f"Changes shipped app, CLI, sync, or release files alongside the guide ({sample}{extra}).")

    # Signal B: Unreleased version mentioned in PR metadata, branch, commits, or added doc lines
    metadata_text = "\n".join(part for part in (pr_title, pr_body, head_branch, commit_msgs) if part)
    added_lines, removed_lines = guide_diff_lines(cwd, base_ref, head_ref)
    added_text = "\n".join(added_lines)
    mentioned_versions = []
    for ver in unreleased_versions:
        ver_pat = re.compile(rf"(?<![0-9.])v?{re.escape(ver)}(?![0-9.])", re.I)
        if ver_pat.search(metadata_text) or ver_pat.search(added_text):
            mentioned_versions.append(ver)
    if mentioned_versions:
        hold_reasons.append(f"Mentions unreleased version {', '.join(f'`v{v}`' for v in mentioned_versions)}.")

    # Signal C: Explicit unreleased intent phrasing in branch name, PR title/body, or commits
    if (head_branch and UNRELEASED_BRANCH_RE.search(head_branch)) or UNRELEASED_TEXT_RE.search(metadata_text):
        hold_reasons.append("Branch name, title, or commit message marks this guide update for a future release.")

    # Signal D: References an unreleased shipped-code PR or issue (in metadata OR added guide text)
    unreleased_refs = extract_unreleased_code_refs(cwd, resolved_tag, base_ref, target_ref)
    if unreleased_refs:
        mentioned_refs = set(ISSUE_REF_RE.findall(metadata_text)) | set(ISSUE_REF_RE.findall(added_text))
        if pr_number is not None:
            mentioned_refs.discard(str(pr_number))
        matched_refs = sorted(mentioned_refs & unreleased_refs, key=int)
        if matched_refs:
            shown = ", ".join(f"`#{n}`" for n in matched_refs[:6])
            hold_reasons.append(
                f"References unreleased code change(s) merged after `{resolved_tag}` ({shown})."
            )

    # Signal E1: Adds new guide page(s) to nav.json
    added_pages = sorted(set(nav_pages_at(cwd, head_ref)) - set(nav_pages_at(cwd, base_ref)))
    if added_pages:
        shown = ", ".join(f"`{p}`" for p in added_pages[:5])
        hold_reasons.append(f"Adds new guide page(s) to `nav.json` ({shown}).")

    # Signal E2: Documents newly added UI labels from *.xcstrings since latest release
    unreleased_ui = extract_unreleased_ui_strings(cwd, resolved_tag, head_ref, target_ref)
    if unreleased_ui:
        added_bold = newly_added_bold_terms(added_lines, removed_lines)
        matched_ui = sorted(added_bold & unreleased_ui)
        if matched_ui:
            shown = ", ".join(f"`{label}`" for label in matched_ui[:6])
            more = f" (+{len(matched_ui) - 6} more)" if len(matched_ui) > 6 else ""
            hold_reasons.append(
                f"Documents UI control(s) introduced after `{resolved_tag}`: {shown}{more}."
            )

    # Signal F: Depends on unreleased doc edits (fails clean 3-way merge or check_docs on docs-live)
    if not dry_run.applicable:
        if dry_run.conflicts:
            hold_reasons.append(
                f"Depends on unreleased guide edits not yet on `{live_label}`: " + "; ".join(dry_run.conflicts[:4])
            )
        if dry_run.check_problems:
            hold_reasons.append(
                f"Applying alone to `{live_label}` fails `check_docs.py` (for example, links to an unreleased page): "
                + "; ".join(dry_run.check_problems[:4])
            )

    if hold_reasons:
        return Classification(
            decision="hold",
            explicit=False,
            reasons=hold_reasons,
            guide_files=guide_files,
            live_ref=resolved_live,
            live_source=live_source,
            release_tag=resolved_tag,
            next_version=next_version,
            dry_run=dry_run,
            override_hint="If every guide edit here already applies to the released app, add the `docs: publish now` label before merging.",
        )

    publish_reasons = [
        f"Guide-only (or non-app) update with no unreleased code, version, issue, or UI-label signals since `{resolved_tag or 'the last release'}`.",
        f"Verified clean 3-way apply and `check_docs.py` on `{live_label}`.",
    ]
    return Classification(
        decision="publish-now",
        explicit=False,
        reasons=publish_reasons,
        guide_files=guide_files,
        live_ref=resolved_live,
        live_source=live_source,
        release_tag=resolved_tag,
        next_version=next_version,
        dry_run=dry_run,
        override_hint="If this documents an unreleased feature, add the `docs: next release` label before merging.",
    )


def render_markdown(result: Classification):
    target_release = f"`v{result.next_version}`" if result.next_version else "the next release"
    live_release = f"`{result.release_tag}`" if result.release_tag else "the current release"

    if result.decision == "hold":
        headline = f"Hold until {target_release}"
        summary = (
            f"Merging to `main` keeps these guide edits queued for {target_release}. "
            f"`deckclip.app/docs` and the GitHub wiki stay on {live_release} (`{LIVE_BRANCH}`) until release."
        )
    elif result.decision == "publish-now":
        headline = f"Publish immediately to live ({live_release})"
        summary = (
            f"Merging to `main` automatically applies these `docs/guide/` edits to `{LIVE_BRANCH}`, "
            f"updates the GitHub wiki, and redeploys `deckclip.app/docs`."
        )
    elif result.decision == "conflict":
        headline = f"Cannot auto-publish to `{LIVE_BRANCH}`"
        summary = (
            f"Explicit immediate publish was requested, but these `docs/guide/` edits do not apply cleanly "
            f"onto `{LIVE_BRANCH}` (for example, they overlap or link to unreleased guide changes)."
        )
    elif result.decision == "error":
        headline = "Conflicting docs delivery settings"
        summary = "Resolve the conflicting labels or `Docs-Release:` trailers before merging."
    else:
        headline = "No user guide changes"
        summary = "No files under `docs/guide/` were modified."

    lines = [
        COMMENT_MARKER,
        f"### Docs delivery: {headline}",
        "",
        summary,
        "",
        "**Why**",
        *(f"- {r}" for r in result.reasons),
    ]
    if result.guide_files:
        shown = ", ".join(f"`{p}`" for p in result.guide_files[:8])
        extra = f" (+{len(result.guide_files) - 8} more)" if len(result.guide_files) > 8 else ""
        lines.extend(["", f"**Guide files ({len(result.guide_files)}):** {shown}{extra}"])
    if result.override_hint:
        lines.extend(["", f"> {result.override_hint}"])
    return "\n".join(lines) + "\n"


def _git_identity_env():
    env = os.environ.copy()
    env.setdefault("GIT_AUTHOR_NAME", BOT_NAME)
    env.setdefault("GIT_AUTHOR_EMAIL", BOT_EMAIL)
    env.setdefault("GIT_COMMITTER_NAME", BOT_NAME)
    env.setdefault("GIT_COMMITTER_EMAIL", BOT_EMAIL)
    return env


def _fetch_live_branch(cwd, remote, live_branch):
    run_git(
        "fetch",
        "--no-tags",
        remote,
        f"{live_branch}:refs/remotes/{remote}/{live_branch}",
        cwd=cwd,
        check=False,
    )


def _push_live_branch(cwd, remote, live_branch):
    return run_git(
        "push",
        remote,
        f"refs/heads/{live_branch}:refs/heads/{live_branch}",
        cwd=cwd,
        check=False,
    )


def _seed_live_base_if_missing(cwd, release_tag, guide_ref, live_branch, base_ref):
    """Build an initial commit on top of base_ref (e.g. main) carrying live docs/guide + .docs-live.json.

    Starting from `main` ensures `docs-live` carries the current docs.yml and check_git_hygiene.py
    while never introducing workflow diffs in the commit itself (keeping GITHUB_TOKEN pushes valid).
    """
    if not ref_exists(base_ref, cwd=cwd):
        raise PublishError(f"Base ref `{base_ref}` does not exist.")
    base_commit = rev_parse(base_ref, cwd=cwd)
    source_guide_ref = guide_ref or release_tag
    if not source_guide_ref or not ref_exists(source_guide_ref, cwd=cwd):
        raise PublishError(f"Guide source ref `{source_guide_ref}` does not exist.")
    source_guide_sha = rev_parse(source_guide_ref, cwd=cwd)

    worktree = Path(tempfile.mkdtemp(prefix="deck-docs-seed-"))
    try:
        run_git("worktree", "add", "--detach", "--quiet", str(worktree), base_commit, cwd=cwd)
        shutil.rmtree(worktree / "docs" / "guide", ignore_errors=True)
        run_git("checkout", source_guide_sha, "--", "docs/guide", cwd=worktree)
        problems, _, _ = check_docs.check_guide(worktree / "docs" / "guide")
        if problems:
            raise PublishError(f"Guide at `{source_guide_ref}` failed check_docs.py:\n" + "\n".join(problems[:10]))

        meta_path = worktree / LIVE_METADATA_FILE
        meta_path.write_text(
            format_live_metadata(release_tag, [release_tag] if release_tag else []),
            encoding="utf-8",
        )
        run_git("add", "-A", "--", "docs/guide", LIVE_METADATA_FILE, cwd=worktree)
        msg = (
            f"docs: initialize {live_branch} for {release_tag or 'current release'} "
            f"with guide from {source_guide_sha[:7]}\n"
        )
        run_git("commit", "--quiet", "-m", msg, cwd=worktree, env=_git_identity_env())
        return rev_parse("HEAD", cwd=worktree)
    finally:
        run_git("worktree", "remove", "--force", str(worktree), cwd=cwd, check=False)
        shutil.rmtree(worktree, ignore_errors=True)


def promote_live(
    *,
    cwd=ROOT,
    base_ref,
    head_ref="HEAD",
    live_branch=LIVE_BRANCH,
    release_tag=None,
    push=False,
    remote="origin",
    source_label=None,
):
    resolved_tag = resolve_latest_release_tag(cwd=cwd, explicit_tag=release_tag)
    head_sha = rev_parse(head_ref, cwd=cwd)
    subject = source_label or git_stdout("log", "-1", "--format=%s", head_sha, cwd=cwd).strip()

    for attempt in range(1, PUSH_MAX_ATTEMPTS + 1):
        if push and attempt > 1:
            _fetch_live_branch(cwd, remote, live_branch)

        live_ref, live_source = resolve_live_ref(
            cwd=cwd,
            release_tag=resolved_tag,
            remote=remote,
            live_branch=live_branch,
        )
        if not live_ref:
            raise PublishError(f"Cannot resolve `{live_branch}` or a release tag baseline.")

        if live_source == "release-tag":
            # Bootstrap from head_ref (so workflows/scripts match main) with release_tag's docs/guide.
            live_sha = _seed_live_base_if_missing(cwd, resolved_tag, resolved_tag, live_branch, head_sha)
        else:
            live_sha = rev_parse(live_ref, cwd=cwd)

        worktree = Path(tempfile.mkdtemp(prefix="deck-docs-live-"))
        try:
            run_git("worktree", "add", "--detach", "--quiet", str(worktree), live_sha, cwd=cwd)
            result = _apply_guide_diff_to_worktree(
                cwd,
                base_ref,
                head_sha,
                live_sha,
                worktree,
                live_label=live_branch,
            )
            if not result.applicable:
                return {"updated": False, "conflict": True, "dry_run": result, "live_sha": live_sha}

            if not result.changed_on_live:
                run_git("update-ref", f"refs/heads/{live_branch}", live_sha, cwd=cwd)
                if push and live_source == "release-tag":
                    proc = _push_live_branch(cwd, remote, live_branch)
                    if proc.returncode != 0:
                        if attempt < PUSH_MAX_ATTEMPTS:
                            time.sleep(min(2 * attempt, 6))
                            continue
                        raise PublishError(f"Failed to push `{live_branch}`: {proc.stderr.strip()}")
                return {"updated": False, "conflict": False, "dry_run": result, "live_sha": live_sha}

            run_git("add", "-A", "--", "docs/guide", cwd=worktree)
            msg = f"docs: publish guide update from {head_sha[:7]}\n\n{subject}\n\nSource-Commit: {head_sha}\n"
            run_git("commit", "--quiet", "-m", msg, cwd=worktree, env=_git_identity_env())
            new_sha = rev_parse("HEAD", cwd=worktree)
            run_git("update-ref", f"refs/heads/{live_branch}", new_sha, cwd=cwd)
        finally:
            run_git("worktree", "remove", "--force", str(worktree), cwd=cwd, check=False)
            shutil.rmtree(worktree, ignore_errors=True)

        if not push:
            return {"updated": True, "conflict": False, "dry_run": result, "live_sha": new_sha}

        proc = _push_live_branch(cwd, remote, live_branch)
        if proc.returncode == 0:
            return {"updated": True, "conflict": False, "dry_run": result, "live_sha": new_sha}
        if attempt < PUSH_MAX_ATTEMPTS:
            time.sleep(min(2 * attempt, 6))
            continue
        raise PublishError(f"Failed to push `{live_branch}` after {PUSH_MAX_ATTEMPTS} attempts: {proc.stderr.strip()}")

    raise PublishError(f"Exhausted retries promoting live guide to `{live_branch}`.")


def promote_release(
    *,
    cwd=ROOT,
    tag,
    live_branch=LIVE_BRANCH,
    push=False,
    remote="origin",
    force=False,
    base_ref="HEAD",
):
    if not ref_exists(tag, cwd=cwd):
        raise PublishError(f"Release tag `{tag}` does not exist locally.")
    tag_commit = rev_parse(tag, cwd=cwd)
    tag_num = parse_version(tag)

    # Validate docs/guide at the released tag before promoting.
    check_wt = Path(tempfile.mkdtemp(prefix="deck-docs-release-check-"))
    try:
        run_git("worktree", "add", "--detach", "--quiet", str(check_wt), tag_commit, cwd=cwd)
        problems, _, _ = check_docs.check_guide(check_wt / "docs" / "guide")
        if problems:
            raise PublishError(f"`{tag}` failed check_docs.py:\n" + "\n".join(problems[:10]))
    finally:
        run_git("worktree", "remove", "--force", str(check_wt), cwd=cwd, check=False)
        shutil.rmtree(check_wt, ignore_errors=True)

    for attempt in range(1, PUSH_MAX_ATTEMPTS + 1):
        if push and attempt > 1:
            _fetch_live_branch(cwd, remote, live_branch)

        existing_live = None
        for candidate in (f"refs/remotes/{remote}/{live_branch}", f"refs/heads/{live_branch}"):
            if ref_exists(candidate, cwd=cwd):
                existing_live = rev_parse(candidate, cwd=cwd)
                break

        if existing_live is None:
            seed_base = base_ref if ref_exists(base_ref, cwd=cwd) else tag_commit
            new_sha = _seed_live_base_if_missing(cwd, tag, tag_commit, live_branch, seed_base)
            run_git("update-ref", f"refs/heads/{live_branch}", new_sha, cwd=cwd)
            updated = True
        else:
            meta = read_live_metadata(cwd, existing_live)
            current_tag = meta["release_tag"]
            promoted_tags = list(meta["promoted_tags"])
            current_num = parse_version(current_tag)
            already_promoted = (
                tag in promoted_tags
                or (tag_num is not None and current_num is not None and tag_num <= current_num)
            )
            if already_promoted and not force:
                run_git("update-ref", f"refs/heads/{live_branch}", existing_live, cwd=cwd)
                return {"updated": False, "live_sha": existing_live, "tag": tag, "tag_commit": tag_commit}

            # Update ONLY docs/guide/** and .docs-live.json on top of existing_live so
            # .github/workflows/** is never modified and GITHUB_TOKEN can always push.
            worktree = Path(tempfile.mkdtemp(prefix="deck-docs-release-"))
            try:
                run_git("worktree", "add", "--detach", "--quiet", str(worktree), existing_live, cwd=cwd)
                shutil.rmtree(worktree / "docs" / "guide", ignore_errors=True)
                run_git("checkout", tag_commit, "--", "docs/guide", cwd=worktree)
                problems, _, _ = check_docs.check_guide(worktree / "docs" / "guide")
                if problems:
                    raise PublishError(f"`{tag}` failed check_docs.py:\n" + "\n".join(problems[:10]))

                next_release_tag = tag
                if current_num and tag_num and current_num > tag_num and not force:
                    next_release_tag = current_tag
                promoted_tags.append(tag)
                (worktree / LIVE_METADATA_FILE).write_text(
                    format_live_metadata(next_release_tag, promoted_tags),
                    encoding="utf-8",
                )
                run_git("add", "-A", "--", "docs/guide", LIVE_METADATA_FILE, cwd=worktree)
                if run_git("diff", "--cached", "--quiet", cwd=worktree, check=False).returncode == 0:
                    new_sha = existing_live
                    updated = False
                else:
                    run_git(
                        "commit",
                        "--quiet",
                        "-m",
                        f"docs: publish guide for {tag}\n\nRelease-Commit: {tag_commit}\n",
                        cwd=worktree,
                        env=_git_identity_env(),
                    )
                    new_sha = rev_parse("HEAD", cwd=worktree)
                    updated = True
                run_git("update-ref", f"refs/heads/{live_branch}", new_sha, cwd=cwd)
            finally:
                run_git("worktree", "remove", "--force", str(worktree), cwd=cwd, check=False)
                shutil.rmtree(worktree, ignore_errors=True)

        if not push or not updated:
            return {"updated": updated, "live_sha": new_sha, "tag": tag, "tag_commit": tag_commit}

        proc = _push_live_branch(cwd, remote, live_branch)
        if proc.returncode == 0:
            return {"updated": True, "live_sha": new_sha, "tag": tag, "tag_commit": tag_commit}
        if attempt < PUSH_MAX_ATTEMPTS:
            time.sleep(min(2 * attempt, 6))
            continue
        raise PublishError(f"Failed to push `{live_branch}` after {PUSH_MAX_ATTEMPTS} attempts: {proc.stderr.strip()}")

    raise PublishError(f"Exhausted retries promoting release `{tag}` to `{live_branch}`.")


def bootstrap(
    *,
    cwd=ROOT,
    release_tag=None,
    guide_ref=None,
    base_ref="HEAD",
    live_branch=LIVE_BRANCH,
    push=False,
    remote="origin",
):
    resolved_tag = resolve_latest_release_tag(cwd=cwd, explicit_tag=release_tag)
    if not resolved_tag or not ref_exists(resolved_tag, cwd=cwd):
        raise PublishError("No published release tag found to bootstrap from.")

    existing = None
    for candidate in (f"refs/remotes/{remote}/{live_branch}", f"refs/heads/{live_branch}"):
        if ref_exists(candidate, cwd=cwd):
            existing = rev_parse(candidate, cwd=cwd)
            break
    if existing:
        run_git("update-ref", f"refs/heads/{live_branch}", existing, cwd=cwd)
        return {"created": False, "live_sha": existing, "release_tag": resolved_tag}

    seed_base = base_ref if ref_exists(base_ref, cwd=cwd) else resolved_tag
    new_sha = _seed_live_base_if_missing(cwd, resolved_tag, guide_ref or resolved_tag, live_branch, seed_base)
    run_git("update-ref", f"refs/heads/{live_branch}", new_sha, cwd=cwd)
    if push:
        proc = _push_live_branch(cwd, remote, live_branch)
        if proc.returncode != 0:
            raise PublishError(f"Failed to push `{live_branch}`: {proc.stderr.strip()}")
    return {"created": True, "live_sha": new_sha, "release_tag": resolved_tag}


def pending_status(*, cwd=ROOT, head_ref="HEAD", live_ref=None, release_tag=None):
    resolved_tag = resolve_latest_release_tag(cwd=cwd, explicit_tag=release_tag)
    resolved_live, live_source = resolve_live_ref(cwd=cwd, live_ref=live_ref, release_tag=resolved_tag)
    mv = marketing_version_at(cwd=cwd, ref=head_ref)
    if not resolved_live:
        return {
            "release_tag": resolved_tag,
            "marketing_version": mv,
            "live_ref": None,
            "live_source": live_source,
            "live_release_tag": None,
            "pending_files": [],
            "pending_commits": [],
        }
    meta = read_live_metadata(cwd, resolved_live)
    live_release_tag = meta["release_tag"] or resolved_tag
    files = changed_files_between(cwd, resolved_live, head_ref)
    guide_files = [p for p in files if is_guide_path(p)]
    commits = []
    if guide_files and live_release_tag and ref_exists(live_release_tag, cwd=cwd):
        commits = [
            line.strip()
            for line in git_stdout(
                "log", "--oneline", f"{live_release_tag}..{head_ref}", "--", *guide_files, cwd=cwd
            ).splitlines()
            if line.strip()
        ]
    return {
        "release_tag": resolved_tag,
        "marketing_version": mv,
        "live_ref": rev_parse(resolved_live, cwd=cwd),
        "live_source": live_source,
        "live_release_tag": live_release_tag,
        "pending_files": guide_files,
        "pending_commits": commits,
    }


def _write_github_output(path, mapping):
    with open(path, "a", encoding="utf-8") as fh:
        for key, value in mapping.items():
            fh.write(f"{key}={value}\n")


def main(argv=None):
    parser = argparse.ArgumentParser(description="Manage release-coupled user guide publishing.")
    sub = parser.add_subparsers(dest="command", required=True)

    p_cls = sub.add_parser("classify", help="Classify whether docs/guide changes publish now or wait for release")
    p_cls.add_argument("--base", required=True, help="Base commit or ref")
    p_cls.add_argument("--head", default="HEAD", help="Head commit or ref")
    p_cls.add_argument("--target-ref", default=None, help="Target branch tip (e.g. origin/main) for unreleased code/UI context")
    p_cls.add_argument("--live-ref", default=None, help="Explicit docs-live ref")
    p_cls.add_argument("--release-tag", default=None, help="Latest published release tag")
    p_cls.add_argument("--label", action="append", default=[], help="PR label (repeatable)")
    p_cls.add_argument("--labels-json", default=None, help="JSON array of PR labels")
    p_cls.add_argument("--pr-number", type=int, default=None)
    p_cls.add_argument("--pr-title", default="")
    p_cls.add_argument("--pr-body-file", type=Path, default=None)
    p_cls.add_argument("--head-branch", default="")
    p_cls.add_argument("--json-out", type=Path, default=None)
    p_cls.add_argument("--markdown-out", type=Path, default=None)
    p_cls.add_argument("--github-output", type=Path, default=None)

    p_live = sub.add_parser("promote-live", help="Apply docs/guide diff from base..head onto docs-live")
    p_live.add_argument("--base", required=True)
    p_live.add_argument("--head", default="HEAD")
    p_live.add_argument("--live-branch", default=LIVE_BRANCH)
    p_live.add_argument("--release-tag", default=None)
    p_live.add_argument("--source-label", default=None)
    p_live.add_argument("--push", action="store_true")
    p_live.add_argument("--remote", default="origin")
    p_live.add_argument("--github-output", type=Path, default=None)

    p_rel = sub.add_parser("promote-release", help="Advance docs-live to a published release tag")
    p_rel.add_argument("--tag", required=True)
    p_rel.add_argument("--live-branch", default=LIVE_BRANCH)
    p_rel.add_argument("--base-ref", default="HEAD")
    p_rel.add_argument("--force", action="store_true", help="Re-apply tag even if already promoted")
    p_rel.add_argument("--push", action="store_true")
    p_rel.add_argument("--remote", default="origin")
    p_rel.add_argument("--github-output", type=Path, default=None)

    p_boot = sub.add_parser("bootstrap", help="Initialize docs-live from current main workflows and a live guide ref")
    p_boot.add_argument("--release-tag", default=None)
    p_boot.add_argument("--guide-ref", default=None, help="Ref whose docs/guide/ is currently live (defaults to release tag)")
    p_boot.add_argument("--base-ref", default="HEAD", help="Branch base carrying current docs workflow (default: HEAD)")
    p_boot.add_argument("--live-branch", default=LIVE_BRANCH)
    p_boot.add_argument("--push", action="store_true")
    p_boot.add_argument("--remote", default="origin")
    p_boot.add_argument("--github-output", type=Path, default=None)

    p_stat = sub.add_parser("status", help="Show unreleased docs/guide changes queued on main")
    p_stat.add_argument("--head", default="HEAD")
    p_stat.add_argument("--live-ref", default=None)
    p_stat.add_argument("--release-tag", default=None)
    p_stat.add_argument("--json", action="store_true")

    args = parser.parse_args(argv)

    if args.command == "classify":
        labels = list(args.label)
        if args.labels_json:
            parsed = json.loads(args.labels_json)
            if isinstance(parsed, list):
                labels.extend(str(item) for item in parsed)
        pr_body = args.pr_body_file.read_text(encoding="utf-8") if args.pr_body_file and args.pr_body_file.is_file() else ""
        result = classify(
            base_ref=args.base,
            head_ref=args.head,
            target_ref=args.target_ref,
            live_ref=args.live_ref,
            release_tag=args.release_tag,
            labels=labels,
            pr_number=args.pr_number,
            pr_title=args.pr_title,
            pr_body=pr_body,
            head_branch=args.head_branch,
        )
        markdown = render_markdown(result)
        if args.json_out:
            args.json_out.parent.mkdir(parents=True, exist_ok=True)
            args.json_out.write_text(json.dumps(result.to_dict(), indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        if args.markdown_out:
            args.markdown_out.parent.mkdir(parents=True, exist_ok=True)
            args.markdown_out.write_text(markdown, encoding="utf-8")
        if args.github_output:
            _write_github_output(
                args.github_output,
                {
                    "decision": result.decision,
                    "explicit": str(result.explicit).lower(),
                    "live_source": result.live_source,
                    "release_tag": result.release_tag or "",
                    "next_version": result.next_version or "",
                    "guide_file_count": str(len(result.guide_files)),
                },
            )
        print(markdown)
        if result.decision == "error":
            return 1
        return 0

    if args.command == "promote-live":
        out = promote_live(
            base_ref=args.base,
            head_ref=args.head,
            live_branch=args.live_branch,
            release_tag=args.release_tag,
            push=args.push,
            remote=args.remote,
            source_label=args.source_label,
        )
        if args.github_output:
            _write_github_output(
                args.github_output,
                {
                    "updated": str(out["updated"]).lower(),
                    "conflict": str(out["conflict"]).lower(),
                    "live_sha": out["live_sha"],
                },
            )
        if out["conflict"]:
            dr = out["dry_run"]
            for msg in dr.conflicts + dr.check_problems:
                print(f"conflict: {msg}", file=sys.stderr)
            return 2
        print(f"promote-live: updated={out['updated']} live_sha={out['live_sha'][:12]}")
        return 0

    if args.command == "promote-release":
        out = promote_release(
            tag=args.tag,
            live_branch=args.live_branch,
            base_ref=args.base_ref,
            force=args.force,
            push=args.push,
            remote=args.remote,
        )
        if args.github_output:
            _write_github_output(
                args.github_output,
                {
                    "updated": str(out["updated"]).lower(),
                    "live_sha": out["live_sha"],
                },
            )
        print(f"promote-release: tag={out['tag']} updated={out['updated']} live_sha={out['live_sha'][:12]}")
        return 0

    if args.command == "bootstrap":
        out = bootstrap(
            release_tag=args.release_tag,
            guide_ref=args.guide_ref,
            base_ref=args.base_ref,
            live_branch=args.live_branch,
            push=args.push,
            remote=args.remote,
        )
        if args.github_output:
            _write_github_output(
                args.github_output,
                {
                    "created": str(out["created"]).lower(),
                    "live_sha": out["live_sha"],
                    "release_tag": out["release_tag"],
                },
            )
        print(f"bootstrap: created={out['created']} release_tag={out['release_tag']} live_sha={out['live_sha'][:12]}")
        return 0

    if args.command == "status":
        info = pending_status(head_ref=args.head, live_ref=args.live_ref, release_tag=args.release_tag)
        if args.json:
            print(json.dumps(info, indent=2, ensure_ascii=False))
        else:
            print(f"Latest release:    {info['release_tag'] or 'none'}")
            print(f"Live release tag:  {info['live_release_tag'] or 'none'}")
            print(f"MARKETING_VERSION: {info['marketing_version'] or 'unknown'}")
            print(f"Live baseline:     {info['live_source']} ({(info['live_ref'] or 'none')[:12]})")
            print(f"Pending files:     {len(info['pending_files'])}")
            for path in info["pending_files"]:
                print(f"  - {path}")
            if info["pending_commits"]:
                print(f"Pending commits ({len(info['pending_commits'])}):")
                for line in info["pending_commits"]:
                    print(f"  - {line}")
        return 0

    return 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except PublishError as exc:
        print(f"docs_publish: {exc}", file=sys.stderr)
        sys.exit(1)
