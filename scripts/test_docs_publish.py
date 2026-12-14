"""Unit and Git integration tests for scripts/docs_publish.py and scripts/build_wiki.py.

Run with:
    python3 -m unittest scripts/test_docs_publish.py
"""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPT_DIR = Path(__file__).resolve().parent
ROOT = SCRIPT_DIR.parent
sys.path.insert(0, str(SCRIPT_DIR))
sys.path.insert(0, str(SCRIPT_DIR / "ci"))

import build_wiki  # noqa: E402
import checks  # noqa: E402
import docs_publish as dp  # noqa: E402


def _git(repo, *args):
    env = os.environ.copy()
    env.update(
        {
            "GIT_AUTHOR_NAME": "Test Author",
            "GIT_AUTHOR_EMAIL": "test@example.com",
            "GIT_COMMITTER_NAME": "Test Author",
            "GIT_COMMITTER_EMAIL": "test@example.com",
        }
    )
    return subprocess.run(
        ["git", *args],
        cwd=repo,
        check=True,
        capture_output=True,
        text=True,
        env=env,
    ).stdout.strip()


def _write(repo, rel_path, content):
    full = repo / rel_path
    full.parent.mkdir(parents=True, exist_ok=True)
    if isinstance(content, bytes):
        full.write_bytes(content)
    else:
        full.write_text(content, encoding="utf-8")


def _page(title, description, body):
    return f"---\ntitle: {title}\ndescription: {description}\n---\n\n{body.strip()}\n"


def _xcstrings(entries):
    strings = {}
    for key, (en, zh) in entries.items():
        strings[key] = {
            "localizations": {
                "en": {"stringUnit": {"state": "translated", "value": en}},
                "zh-Hans": {"stringUnit": {"state": "translated", "value": zh}},
            }
        }
    return json.dumps({"sourceLanguage": "en", "strings": strings, "version": "1.0"}, indent=2) + "\n"


def _pbxproj(version):
    return (
        "\t\tAABBCCDDEEFF001122334455 /* Release */ = {\n"
        "\t\t\tisa = XCBuildConfiguration;\n"
        "\t\t\tbuildSettings = {\n"
        f"\t\t\t\tMARKETING_VERSION = {version};\n"
        "\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.yuzeguitar.Deck;\n"
        "\t\t\t};\n"
        "\t\t};\n"
    )


class SyntheticRepoMixin:
    def make_repo(self):
        base = Path(tempfile.mkdtemp(prefix="deck-docs-test-"))
        self.addCleanup(shutil.rmtree, base, True)
        repo = base / "repo"
        remote = base / "remote.git"
        repo.mkdir()
        _git(base, "init", "--bare", "--quiet", str(remote))
        _git(repo, "init", "--initial-branch=main", "--quiet")
        _git(repo, "remote", "add", "origin", str(remote))

        nav = {
            "languages": ["en", "zh-cn"],
            "sections": [
                {
                    "id": "get-started",
                    "title": {"en": "Get started", "zh-cn": "入门"},
                    "pages": ["index", "get-started/installation"],
                }
            ],
        }
        _write(repo, "docs/guide/nav.json", json.dumps(nav, indent=2) + "\n")
        _write(
            repo,
            "docs/guide/en/index.md",
            _page("Overview", "About Deck.", "## Basics\n\nCopy and paste with [Installation](get-started/installation.md)."),
        )
        _write(
            repo,
            "docs/guide/zh-cn/index.md",
            _page("概览", "关于 Deck。", "## 基础\n\n查看 [安装](get-started/installation.md)。"),
        )
        _write(
            repo,
            "docs/guide/en/get-started/installation.md",
            _page(
                "Installation",
                "Install Deck.",
                "## Install\n\nRun `brew install --cask deckclip`.\n\n## Permissions\n\nGrant **Accessibility**.\n\n## Shortcuts\n\nOpen Deck with **⌘⇧V**.",
            ),
        )
        _write(
            repo,
            "docs/guide/zh-cn/get-started/installation.md",
            _page(
                "安装",
                "安装 Deck。",
                "## 安装\n\n运行 `brew install --cask deckclip`。\n\n## 权限\n\n授予 **辅助功能**。\n\n## 快捷键\n\n按 **⌘⇧V** 打开 Deck。",
            ),
        )
        _write(repo, "Deck/App.swift", "struct App {}\n")
        _write(repo, "Deck/Resources/Localizable.xcstrings", _xcstrings({"Accessibility": ("Accessibility", "辅助功能")}))
        _write(repo, "Deck.xcodeproj/project.pbxproj", _pbxproj("1.4.7"))
        _write(repo, "legal/PRIVACY.md", "# Privacy\n")

        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Release v1.4.7")
        _git(repo, "tag", "v1.4.7")
        _git(repo, "branch", "docs-live", "v1.4.7")
        _git(repo, "push", "--quiet", "origin", "main", "docs-live", "v1.4.7")

        # Start next cycle 1.4.8 on main.
        _write(repo, "Deck.xcodeproj/project.pbxproj", _pbxproj("1.4.8"))
        _write(repo, "releases/1.4.8/en.md", "# \n\n### New\n")
        _write(repo, "releases/1.4.8/zh-cn.md", "# \n\n### 新增\n")
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Start 1.4.8")
        _git(repo, "push", "--quiet", "origin", "main")
        return repo, remote


class ClassificationTests(SyntheticRepoMixin, unittest.TestCase):
    def test_code_and_docs_pr_holds_automatically(self):
        repo, _ = self.make_repo()
        base = _git(repo, "rev-parse", "HEAD")
        _write(repo, "Deck/PasteStack.swift", "struct PasteStack {}\n")
        _write(
            repo,
            "docs/guide/en/get-started/installation.md",
            _page(
                "Installation",
                "Install Deck.",
                "## Install\n\nRun `brew install --cask deckclip`.\n\n## Permissions\n\nGrant **Accessibility**.\n\n## Shortcuts\n\nOpen Deck with **⇧⌘V**.",
            ),
        )
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Add Paste Stack and update docs")
        head = _git(repo, "rev-parse", "HEAD")

        res = dp.classify(cwd=repo, base_ref=base, head_ref=head, release_tag="v1.4.7")
        self.assertEqual(res.decision, "hold")
        self.assertFalse(res.explicit)
        self.assertTrue(any("shipped app" in r for r in res.reasons))

    def test_live_docs_only_fix_publishes_automatically(self):
        repo, _ = self.make_repo()
        base = _git(repo, "rev-parse", "HEAD")
        _write(
            repo,
            "docs/guide/en/get-started/installation.md",
            _page(
                "Installation",
                "Install Deck.",
                "## Install\n\nRun `brew install --cask yuzeguitarist-deck`.\n\n## Permissions\n\nGrant **Accessibility**.\n\n## Shortcuts\n\nOpen Deck with **⌘⇧V**.",
            ),
        )
        _write(
            repo,
            "docs/guide/zh-cn/get-started/installation.md",
            _page(
                "安装",
                "安装 Deck。",
                "## 安装\n\n运行 `brew install --cask yuzeguitarist-deck`。\n\n## 权限\n\n授予 **辅助功能**。\n\n## 快捷键\n\n按 **⌘⇧V** 打开 Deck。",
            ),
        )
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Install Deck from official Homebrew cask")
        head = _git(repo, "rev-parse", "HEAD")

        res = dp.classify(cwd=repo, base_ref=base, head_ref=head, release_tag="v1.4.7")
        self.assertEqual(res.decision, "publish-now")
        self.assertFalse(res.explicit)
        self.assertTrue(res.dry_run.applicable)
        self.assertTrue(res.dry_run.changed_on_live)

    def test_legal_and_docs_pr_publishes_automatically(self):
        repo, _ = self.make_repo()
        base = _git(repo, "rev-parse", "HEAD")
        _write(repo, "legal/PRIVACY.md", "# Privacy\n\nUpdated.\n")
        _write(
            repo,
            "docs/guide/en/index.md",
            _page("Overview", "About Deck.", "## Basics\n\nCopy and paste safely with [Installation](get-started/installation.md)."),
        )
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Update privacy wording")
        head = _git(repo, "rev-parse", "HEAD")

        res = dp.classify(cwd=repo, base_ref=base, head_ref=head, release_tag="v1.4.7")
        self.assertEqual(res.decision, "publish-now")

    def test_docs_only_pr_referencing_unreleased_code_pr_holds(self):
        repo, _ = self.make_repo()
        _write(repo, "Deck/Search.swift", "struct Search {}\n")
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Add faceted search (#248)")
        base = _git(repo, "rev-parse", "HEAD")

        _write(
            repo,
            "docs/guide/en/index.md",
            _page("Overview", "About Deck.", "## Basics\n\nSearch with [Installation](get-started/installation.md)."),
        )
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Document combined search for #248")
        head = _git(repo, "rev-parse", "HEAD")

        res = dp.classify(cwd=repo, base_ref=base, head_ref=head, target_ref=base, release_tag="v1.4.7")
        self.assertEqual(res.decision, "hold")
        self.assertTrue(any("#248" in r for r in res.reasons))

    def test_docs_only_pr_mentioning_unreleased_version_or_branch_holds(self):
        repo, _ = self.make_repo()
        base = _git(repo, "rev-parse", "HEAD")
        _write(
            repo,
            "docs/guide/en/index.md",
            _page("Overview", "About Deck.", "## Basics\n\nSince 1.4.8, check [Installation](get-started/installation.md)."),
        )
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Update overview")
        head = _git(repo, "rev-parse", "HEAD")

        res = dp.classify(cwd=repo, base_ref=base, head_ref=head, release_tag="v1.4.7", head_branch="guide-next")
        self.assertEqual(res.decision, "hold")
        self.assertTrue(any("v1.4.8" in r for r in res.reasons))
        self.assertTrue(any("future release" in r for r in res.reasons))

    def test_docs_only_pr_with_unreleased_ui_labels_holds_even_on_stale_branch(self):
        repo, _ = self.make_repo()
        stale_base = _git(repo, "rev-parse", "HEAD")

        # Main receives a feature with new localized UI strings after branch diverged.
        _write(
            repo,
            "Deck/Resources/Localizable.xcstrings",
            _xcstrings(
                {
                    "Accessibility": ("Accessibility", "辅助功能"),
                    "Paste Stack": ("Paste Stack", "粘贴栈"),
                    "Compact List": ("Compact List", "紧凑列表"),
                }
            ),
        )
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Add Paste Stack UI")
        main_tip = _git(repo, "rev-parse", "HEAD")

        # Separate docs-only branch created from stale_base with generic title/message.
        _git(repo, "checkout", "--quiet", "-b", "docs-tweak", stale_base)
        _write(
            repo,
            "docs/guide/en/index.md",
            _page(
                "Overview",
                "About Deck.",
                "## Basics\n\nTry **Paste Stack** and **Compact List** after [Installation](get-started/installation.md).",
            ),
        )
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Update overview guide")
        head = _git(repo, "rev-parse", "HEAD")

        res = dp.classify(cwd=repo, base_ref=stale_base, head_ref=head, target_ref=main_tip, release_tag="v1.4.7")
        self.assertEqual(res.decision, "hold")
        self.assertTrue(any("Paste Stack" in r for r in res.reasons))

    def test_adding_new_nav_page_holds_automatically(self):
        repo, _ = self.make_repo()
        base = _git(repo, "rev-parse", "HEAD")
        nav = json.loads((repo / "docs/guide/nav.json").read_text(encoding="utf-8"))
        nav["sections"][0]["pages"].append("get-started/sync")
        _write(repo, "docs/guide/nav.json", json.dumps(nav, indent=2) + "\n")
        _write(repo, "docs/guide/en/get-started/sync.md", _page("Sync", "Sync devices.", "## Nearby\n\nSync locally."))
        _write(repo, "docs/guide/zh-cn/get-started/sync.md", _page("同步", "同步设备。", "## 附近\n\n本地同步。"))
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Add sync guide")
        head = _git(repo, "rev-parse", "HEAD")

        res = dp.classify(cwd=repo, base_ref=base, head_ref=head, release_tag="v1.4.7")
        self.assertEqual(res.decision, "hold")
        self.assertTrue(any("nav.json" in r for r in res.reasons))

    def test_docs_depending_on_unreleased_doc_edits_or_pages_holds_automatically(self):
        repo, _ = self.make_repo()
        # First: an unreleased doc edit lands on main (not on docs-live).
        _write(
            repo,
            "docs/guide/en/get-started/installation.md",
            _page(
                "Installation",
                "Install Deck.",
                "## Install\n\nRun `brew install --cask deckclip`.\n\n## Permissions\n\nGrant **Accessibility**.\n\n## Shortcuts\n\nOpen Deck with **⇧⌘V** and **⌥P**.",
            ),
        )
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Document unreleased shortcut")
        base = _git(repo, "rev-parse", "HEAD")

        # Follow-up docs-only edit tweaks that exact unreleased line -> conflicts with docs-live.
        _write(
            repo,
            "docs/guide/en/get-started/installation.md",
            _page(
                "Installation",
                "Install Deck.",
                "## Install\n\nRun `brew install --cask deckclip`.\n\n## Permissions\n\nGrant **Accessibility**.\n\n## Shortcuts\n\nOpen Deck with **⇧⌘V** or pin with **⌥P**.",
            ),
        )
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Clarify pin shortcut wording")
        head = _git(repo, "rev-parse", "HEAD")

        res = dp.classify(cwd=repo, base_ref=base, head_ref=head, release_tag="v1.4.7")
        self.assertEqual(res.decision, "hold")
        self.assertFalse(res.dry_run.applicable)
        self.assertTrue(res.dry_run.conflicts)

        # Explicit docs: publish now on a conflicting edit returns conflict instead of corrupting live.
        forced = dp.classify(
            cwd=repo,
            base_ref=base,
            head_ref=head,
            release_tag="v1.4.7",
            labels=("docs: publish now",),
        )
        self.assertEqual(forced.decision, "conflict")

    def test_broken_link_to_unreleased_page_blocks_live_publish(self):
        repo, _ = self.make_repo()
        nav = json.loads((repo / "docs/guide/nav.json").read_text(encoding="utf-8"))
        nav["sections"][0]["pages"].append("get-started/sync")
        _write(repo, "docs/guide/nav.json", json.dumps(nav, indent=2) + "\n")
        _write(repo, "docs/guide/en/get-started/sync.md", _page("Sync", "Sync devices.", "## Nearby\n\nSync locally."))
        _write(repo, "docs/guide/zh-cn/get-started/sync.md", _page("同步", "同步设备。", "## 附近\n\n本地同步。"))
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Add unreleased sync page on main")
        base = _git(repo, "rev-parse", "HEAD")

        # Now link to sync.md from index.md; passes on main, fails check_docs on docs-live!
        _write(
            repo,
            "docs/guide/en/index.md",
            _page("Overview", "About Deck.", "## Basics\n\nSee [Sync](get-started/sync.md) and [Installation](get-started/installation.md)."),
        )
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Link sync from overview")
        head = _git(repo, "rev-parse", "HEAD")

        res = dp.classify(cwd=repo, base_ref=base, head_ref=head, release_tag="v1.4.7")
        self.assertEqual(res.decision, "hold")
        self.assertFalse(res.dry_run.applicable)
        self.assertTrue(res.dry_run.check_problems)

    def test_explicit_labels_and_trailers_and_conflict_error(self):
        repo, _ = self.make_repo()
        base = _git(repo, "rev-parse", "HEAD")
        _write(repo, "Deck/App.swift", "struct App { let x = 1 }\n")
        _write(
            repo,
            "docs/guide/en/get-started/installation.md",
            _page(
                "Installation",
                "Install Deck.",
                "## Install\n\nRun `brew install --cask yuzeguitarist-deck`.\n\n## Permissions\n\nGrant **Accessibility**.\n\n## Shortcuts\n\nOpen Deck with **⌘⇧V**.",
            ),
        )
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Fix install docs alongside refactor\n\nDocs-Release: live")
        head = _git(repo, "rev-parse", "HEAD")

        # Trailer overrides automatic code-coupled hold.
        res_live = dp.classify(cwd=repo, base_ref=base, head_ref=head, release_tag="v1.4.7")
        self.assertEqual(res_live.decision, "publish-now")
        self.assertTrue(res_live.explicit)

        # Label overrides trailer.
        res_next = dp.classify(
            cwd=repo,
            base_ref=base,
            head_ref=head,
            release_tag="v1.4.7",
            labels=("docs: next release",),
        )
        self.assertEqual(res_next.decision, "hold")
        self.assertTrue(res_next.explicit)

        # Both labels present -> error.
        res_err = dp.classify(
            cwd=repo,
            base_ref=base,
            head_ref=head,
            release_tag="v1.4.7",
            labels=("docs: publish now", "docs: next release"),
        )
        self.assertEqual(res_err.decision, "error")


class PromotionAndReleaseTests(SyntheticRepoMixin, unittest.TestCase):
    def test_three_way_promote_live_skips_unreleased_hunks_and_release_advances_append_only(self):
        repo, _ = self.make_repo()

        # 1. Held unreleased feature edits the bottom section of installation.md on main.
        _write(
            repo,
            "docs/guide/en/get-started/installation.md",
            _page(
                "Installation",
                "Install Deck.",
                "## Install\n\nRun `brew install --cask deckclip`.\n\n## Permissions\n\nGrant **Accessibility**.\n\n## Shortcuts\n\nOpen Deck with **⇧⌘V**.",
            ),
        )
        _write(repo, "Deck/NewShortcut.swift", "let shortcut = true\n")
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Change default shortcut in 1.4.8")

        # 2. Live fix edits the TOP section of the SAME file (Homebrew cask) on main.
        fix_base = _git(repo, "rev-parse", "HEAD")
        _write(
            repo,
            "docs/guide/en/get-started/installation.md",
            _page(
                "Installation",
                "Install Deck.",
                "## Install\n\nRun `brew install --cask yuzeguitarist-deck`.\n\n## Permissions\n\nGrant **Accessibility**.\n\n## Shortcuts\n\nOpen Deck with **⇧⌘V**.",
            ),
        )
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Use official Homebrew cask")
        fix_head = _git(repo, "rev-parse", "HEAD")

        cls = dp.classify(cwd=repo, base_ref=fix_base, head_ref=fix_head, release_tag="v1.4.7")
        self.assertEqual(cls.decision, "publish-now")

        promoted = dp.promote_live(cwd=repo, base_ref=fix_base, head_ref=fix_head, release_tag="v1.4.7", push=True)
        self.assertTrue(promoted["updated"])
        self.assertFalse(promoted["conflict"])

        # docs-live MUST have the Homebrew fix AND still keep the v1.4.7 shortcut (NOT ⇧⌘V)!
        live_text = dp.git_show_text("docs-live", "docs/guide/en/get-started/installation.md", cwd=repo)
        self.assertIn("yuzeguitarist-deck", live_text)
        self.assertIn("**⌘⇧V**", live_text)
        self.assertNotIn("**⇧⌘V**", live_text)

        # Pending status shows the unreleased shortcut change still queued.
        status = dp.pending_status(cwd=repo, head_ref="main", release_tag="v1.4.7")
        self.assertEqual(status["pending_files"], ["docs/guide/en/get-started/installation.md"])

        # 3. Release v1.4.8 -> append-only merge advances docs-live cleanly without force push!
        live_before_release = _git(repo, "rev-parse", "docs-live")
        _git(repo, "tag", "v1.4.8", fix_head)
        rel = dp.promote_release(cwd=repo, tag="v1.4.8", push=True)
        self.assertTrue(rel["updated"])

        # Strictly fast-forward over previous docs-live AND exact tree match with v1.4.8.
        _git(repo, "merge-base", "--is-ancestor", live_before_release, "docs-live")
        self.assertEqual(_git(repo, "rev-parse", "docs-live^{tree}"), _git(repo, "rev-parse", "v1.4.8^{tree}"))
        live_after_release = dp.git_show_text("docs-live", "docs/guide/en/get-started/installation.md", cwd=repo)
        self.assertIn("**⇧⌘V**", live_after_release)
        self.assertIn("yuzeguitarist-deck", live_after_release)

        # Idempotent second run.
        rel2 = dp.promote_release(cwd=repo, tag="v1.4.8", push=True)
        self.assertFalse(rel2["updated"])

    def test_bootstrap_initializes_docs_live_from_release_and_live_guide(self):
        repo, _ = self.make_repo()
        # Simulate fresh repository before docs-live exists.
        _git(repo, "push", "--quiet", "origin", "--delete", "docs-live")
        _git(repo, "branch", "-D", "docs-live")

        _write(
            repo,
            "docs/guide/en/get-started/installation.md",
            _page(
                "Installation",
                "Install Deck.",
                "## Install\n\nRun `brew install --cask yuzeguitarist-deck`.\n\n## Permissions\n\nGrant **Accessibility**.\n\n## Shortcuts\n\nOpen Deck with **⌘⇧V**.",
            ),
        )
        _git(repo, "add", "-A")
        _git(repo, "commit", "--quiet", "-m", "Update brew cask")

        boot = dp.bootstrap(cwd=repo, release_tag="v1.4.7", guide_ref="main", push=True)
        self.assertTrue(boot["created"])
        live_text = dp.git_show_text("docs-live", "docs/guide/en/get-started/installation.md", cwd=repo)
        self.assertIn("yuzeguitarist-deck", live_text)
        # Non-guide files (like MARKETING_VERSION) remain at v1.4.7 on docs-live.
        self.assertEqual(dp.marketing_version_at(cwd=repo, ref="docs-live"), "1.4.7")

    def test_build_wiki_respects_custom_ref_and_guide_path(self):
        repo, _ = self.make_repo()
        _write(repo, "docs/guide/images/demo.png", b"\x89PNG\r\n\x1a\n")
        _write(
            repo,
            "docs/guide/en/index.md",
            _page("Overview", "About Deck.", "## Basics\n\n![Demo](../images/demo.png)\n\nSee [Installation](get-started/installation.md)."),
        )
        wiki = repo.parent / "wiki"
        wiki.mkdir()
        _git(wiki, "init", "--quiet")

        build_wiki.build(wiki, guide=repo / "docs/guide", ref="docs-live")
        home = (wiki / "Home.md").read_text(encoding="utf-8")
        footer = (wiki / "_Footer.md").read_text(encoding="utf-8")
        self.assertIn("/raw/docs-live/docs/guide/images/demo.png", home)
        self.assertIn("/tree/docs-live/docs/guide", footer)


class RepoConsistencyTests(unittest.TestCase):
    def test_shipped_paths_cover_ci_app_and_deckclip_inputs(self):
        for pattern in (*checks.APP, *checks.DECKCLIP):
            probe = pattern.rstrip("/") + ("/dummy.swift" if pattern.endswith("/") else "")
            if probe.startswith("DeckTests/"):
                continue
            self.assertTrue(
                dp.is_shipped_path(probe),
                f"{pattern} from scripts/ci/checks.py is not covered by SHIPPED_PATHS in scripts/docs_publish.py",
            )


if __name__ == "__main__":
    unittest.main()
