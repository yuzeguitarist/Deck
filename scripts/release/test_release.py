"""Tests of the release scripts: python3 -m unittest discover -s scripts/release"""

import contextlib
import io
from pathlib import Path
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))

import notes  # noqa: E402
import project  # noqa: E402
import start  # noqa: E402


ENGLISH = """# Aurora

### New

- **Shorter start** (#12)
  Deck opens sooner.

- **One more thing**
  With two parts:
  - the first
  - the second

### Fixed

- **A crash** (#34 #56)
"""
CHINESE = """# Aurora

### 新增

- **启动更快**（#12）
  打开 Deck 的时间更短。

- **还有一件事**
  分两部分：
  - 第一部分
  - 第二部分

### 修复

- **一处崩溃**（#34 #56）
"""


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        quiet = contextlib.redirect_stdout(io.StringIO())
        quiet.__enter__()
        self.addCleanup(quiet.__exit__, None, None, None)
        self.root = Path(folder.name)
        (self.root / "Deck.xcodeproj").mkdir()
        for name in (project.PROJECT, "CHANGELOG.md", "CHANGELOG_CN.md"):
            shutil.copy(project.ROOT / name, self.root / name)
        # The repository's own state must not decide whether these tests pass.
        for name in ("CHANGELOG.md", "CHANGELOG_CN.md"):
            above, entries = notes.split_entries((self.root / name).read_text(encoding="utf-8"))
            old = [part for tag, part in entries if tag in ("v1.4.6", "v1.4.5", "v1.1.0(fix)")]
            self.assertEqual(len(old), 3)
            (self.root / name).write_text(above + "".join(old), encoding="utf-8")
        project.set_version("1.4.7", self.root)
        self.write(ENGLISH, CHINESE)

    def write(self, english, chinese, version="1.4.7"):
        folder = self.root / "releases" / version
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "en.md").write_text(english, encoding="utf-8")
        (folder / "zh-cn.md").write_text(chinese, encoding="utf-8")

    def changelogs(self):
        return [(self.root / name).read_text(encoding="utf-8") for name in ("CHANGELOG.md", "CHANGELOG_CN.md")]

    def assertProblem(self, words, call, *arguments):
        with self.assertRaises(notes.Problem) as raised:
            call(*arguments)
        self.assertIn(words, str(raised.exception))

    def test_version_of_the_app_target_only(self):
        before = (self.root / project.PROJECT).read_text(encoding="utf-8")
        project.set_version("2.0.10", self.root)
        self.assertEqual(project.version(self.root), "2.0.10")
        after = (self.root / project.PROJECT).read_text(encoding="utf-8")
        self.assertEqual(after.replace("MARKETING_VERSION = 2.0.10;", "MARKETING_VERSION = 1.4.7;"), before)
        self.assertEqual(after.count("MARKETING_VERSION = 2.0.10;"), 2)
        self.assertRegex(project.setting("DEVELOPMENT_TEAM", self.root), r"^\w{10}$")

    def test_changelogs_gain_the_version_and_keep_the_rest(self):
        before = self.changelogs()
        notes.main(["changelog"], self.root)
        after = self.changelogs()
        for old, new, language in zip(before, after, ("en", "zh-cn")):
            above, entries = notes.split_entries(new)
            self.assertEqual(entries[0][0], "v1.4.7")
            self.assertEqual(above + "".join(part for _, part in entries[1:]), old)
            self.assertIn("### New" if language == "en" else "### 新增", entries[0][1])
        self.assertIsNone(notes.CJK.search(notes.split_entries(after[0])[1][0][1]))
        notes.main(["check", "--release"], self.root)
        # Writing again changes nothing; changed notes replace the entry.
        notes.main(["changelog"], self.root)
        self.assertEqual(self.changelogs(), after)
        self.write(ENGLISH.replace("sooner", "at once"), CHINESE)
        self.assertProblem("differs from", notes.main, ["check"], self.root)
        notes.main(["changelog"], self.root)
        self.assertEqual(self.changelogs()[0], after[0].replace("sooner", "at once"))

    def test_notes_in_progress_pass_until_the_release(self):
        self.write("# \n\n### New\n", "# \n\n### 新增\n")
        notes.main(["check"], self.root)
        self.assertProblem("no name", notes.main, ["check", "--release"], self.root)
        self.write("# Aurora\n", "# Aurora\n")
        self.assertProblem("releases/1.4.7/en.md: no points", notes.main, ["check", "--release"], self.root)
        self.write(ENGLISH + "\n### Improved\n", CHINESE + "\n### 改进\n")
        self.assertProblem("no points under “Improved”", notes.main, ["changelog"], self.root)
        self.write(ENGLISH + "\n<!-- more to come -->\n", CHINESE)
        notes.main(["check"], self.root)
        self.assertProblem("still has a comment", notes.main, ["body"], self.root)
        self.write(ENGLISH, CHINESE)
        self.assertProblem("not in the changelogs", notes.main, ["check", "--release"], self.root)
        shutil.rmtree(self.root / "releases")
        notes.main(["check"], self.root)
        self.assertProblem("releases/1.4.7: missing", notes.main, ["check", "--release"], self.root)

    def test_languages_say_the_same(self):
        cases = {
            "is named": (ENGLISH, CHINESE.replace("# Aurora", "# Borealis", 1)),
            "Chinese character": (ENGLISH.replace("sooner.", "sooner。"), CHINESE),
            "sections in English": (ENGLISH, CHINESE.split("### 修复")[0]),
            "points in English": (ENGLISH, CHINESE.replace("- **一处崩溃**（#34 #56）\n", "- **一处崩溃**（#34 #56）\n\n- **又一处**\n")),
            "not translated": (ENGLISH, CHINESE.replace("- **一处崩溃**（#34 #56）", "- **A crash** (#34 #56)")),
            "different issues": (ENGLISH, CHINESE.replace("#56", "#57")),
            "title in bold": (ENGLISH.replace("**A crash**", "A crash"), CHINESE),
            "needs a": (ENGLISH.replace("### New\n\n", ""), CHINESE),
            "expected a section": (ENGLISH.replace("  Deck opens", "Deck opens"), CHINESE),
            "first line": (ENGLISH.replace("# Aurora\n", "Aurora\n", 1), CHINESE),
        }
        for words, (english, chinese) in cases.items():
            with self.subTest(words):
                self.write(english, chinese)
                self.assertProblem(words, notes.main, ["check"], self.root)
        self.write(ENGLISH, CHINESE)
        (self.root / "releases/1.4.7/zh-cn.md").unlink()
        self.assertProblem("releases/1.4.7/zh-cn.md: missing", notes.main, ["check"], self.root)

    def test_github_release(self):
        written = notes.read(self.root, "1.4.7")
        self.assertEqual(notes.title("1.4.7", written), "v1.4.7 | Aurora")
        body = notes.body("1.4.7", written)
        # Versions of Deck up to 1.4.6 show what follows the first rule of a body that starts like this.
        self.assertTrue(body.startswith('<p align="center">\n'))
        shown = body.split("\n---\n", 1)[1]
        chinese, english = shown.split("<!-- deck-notes:en -->\n")
        self.assertIn("<!-- deck-notes:zh-cn -->\n## 更新说明 v1.4.7\n\n### 新增\n", chinese)
        self.assertTrue(english.startswith("## Release Notes v1.4.7\n\n### New\n"))
        self.assertIsNone(notes.CJK.search(english))

    def test_next_version(self):
        notes.main(["changelog"], self.root)
        folder = start.start("1.5.0", self.root)
        self.assertEqual(project.version(self.root), "1.5.0")
        self.assertEqual(sorted(path.name for path in folder.iterdir()), ["en.md", "zh-cn.md"])
        notes.main(["check"], self.root)
        self.assertProblem("no name", notes.main, ["check", "--release"], self.root)
        for version in ("1.5.0", "1.4.10", "1.5", "v1.6.0"):
            with self.subTest(version), self.assertRaises(notes.Problem):
                start.start(version, self.root)

    def test_no_entry_below_a_newer_one(self):
        project.set_version("1.4.5", self.root)
        self.write(ENGLISH, CHINESE, "1.4.5")
        notes.main(["changelog"], self.root)  # replaces the entry that is there
        project.set_version("1.4.4", self.root)
        self.write(ENGLISH, CHINESE, "1.4.4")
        self.assertProblem("older than", notes.main, ["changelog"], self.root)


if __name__ == "__main__":
    unittest.main()
