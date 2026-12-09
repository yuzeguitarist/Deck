"""Tests of the choice of checks: python3 -m unittest discover -s scripts/ci"""

from collections import defaultdict
from pathlib import Path
import re
import subprocess
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import checks  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = (ROOT / ".github/workflows/ci.yml").read_text(encoding="utf-8")
JOBS = dict(re.findall(r"^  ([\w-]+):\n((?:(?:    .*)?\n)+)", WORKFLOW.split("\njobs:\n")[1], re.M))


def listed(*arguments):
    output = subprocess.run(["git", "ls-files", "-z", *arguments], cwd=ROOT, check=True, capture_output=True, text=True)
    return output.stdout.split("\0")[:-1]


FILES = listed()


def needed(path):
    """The checks that have the path among their inputs, and the app for those that run it."""
    found = {check for check in checks.CHECKS if checks.is_input(check, path)}
    return frozenset(found | ({"app"} if found & checks.NEED_APP else set()))


class InputTests(unittest.TestCase):
    def test_every_file_belongs_somewhere(self):
        general = {check for check, patterns in checks.CHECKS.items() if patterns == checks.EVERYTHING}
        for path in FILES:
            is_used = needed(path) - general or any(checks.matches(pattern, path) for pattern in checks.UNUSED)
            self.assertTrue(is_used, f"{path} is neither an input of a check nor in UNUSED in scripts/ci/checks.py")

    def test_every_pattern_means_what_git_takes_it_for(self):
        for pattern in sorted({it for patterns in (*checks.CHECKS.values(), checks.MACHINERY, checks.UNUSED) for it in patterns}):
            expected = [path for path in FILES if checks.matches(pattern, path)]
            self.assertTrue(expected or pattern.startswith("**/"), f"{pattern} in scripts/ci/checks.py stands for no file")
            self.assertEqual(listed("--cached", "--ignored", f"--exclude={checks.sparse(pattern)}"), expected, pattern)

    def test_every_combination_of_changes(self):
        """Files that need the same checks are alike. Starting from no change, every kind of file is added to every
        choice that can come up, so each combination of kinds is on one of the ways."""
        kinds = {}
        for path in FILES:
            kinds.setdefault(needed(path), path)
        ways, waiting = {frozenset(): []}, [frozenset()]
        while waiting:
            before = waiting.pop()
            for kind, path in kinds.items():
                after = before | kind
                self.assertEqual(checks.select([*ways[before], path]).keys(), after)
                if after not in ways:
                    ways[after] = [*ways[before], path]
                    waiting.append(after)

    def test_machinery_needs_every_check(self):
        for path in (".github/workflows/ci.yml", "scripts/ci/checks.py", "scripts/ci/new.py"):
            self.assertEqual(checks.select([path]).keys(), checks.CHECKS.keys())


class EventTests(unittest.TestCase):
    everything = checks.CHECKS.keys() - {checks.NEEDS_CHANGE}

    def test_requests(self):
        self.assertEqual(checks.choose("workflow_dispatch", "", "all")[0].keys(), self.everything)
        self.assertEqual(checks.choose("workflow_dispatch", "", "proofs")[0].keys(), {"proofs"})
        self.assertEqual(checks.choose("workflow_dispatch", "", "chat-window")[0].keys(), {"app", "chat-window"})

    def test_schedules(self):
        long, daily = checks.LONG_FUZZ, "23 4 * * *"
        self.assertEqual(checks.choose("schedule", "", long)[0].keys(), {"swift-fuzz", "deckclip-fuzz"})
        self.assertEqual(checks.choose("schedule", "", daily)[0].keys(), self.everything)
        self.assertEqual(set(re.findall(r"cron: '(.+?)'", WORKFLOW)), {long, daily})
        self.assertEqual(set(re.findall(r"github\.event\.schedule == '(.+?)'", WORKFLOW)), {long})

    def test_changes_without_an_earlier_commit_need_every_check(self):
        for event, base in (("push", "0" * 40), ("push", ""), ("merge_group", "")):
            self.assertEqual(checks.choose(event, base, "")[0].keys(), checks.CHECKS.keys())
        missing = subprocess.CalledProcessError(128, "git")
        with mock.patch.object(checks, "git", side_effect=missing):
            self.assertEqual(checks.choose("push", "1" * 40, "")[0].keys(), checks.CHECKS.keys())


class WorkflowTests(unittest.TestCase):
    def test_every_check_is_a_job(self):
        self.assertEqual(
            list(JOBS), ["changes", *checks.CHECKS, "report-swift-fuzz", "report-deckclip-fuzz", "result"])
        self.assertEqual(re.findall(r"^          - (\S+)$", WORKFLOW.split("\npermissions:")[0], re.M),
                         ["all", *(check for check in checks.CHECKS if check != checks.NEEDS_CHANGE)])
        self.assertEqual(re.findall(r"^      - (\S+)$", JOBS["result"], re.M), ["changes", *checks.CHECKS])

    def test_a_release_waits_for_jobs_that_exist(self):
        release = (ROOT / ".github/workflows/release.yml").read_text(encoding="utf-8")
        names = re.findall(r'"(.+?)"', re.search(r"for name in (.+?); do", release, re.S)[1])
        self.assertIn("App build", names)
        for name in names:
            self.assertTrue(name == "Git hygiene" or f"\n    name: {name}\n" in WORKFLOW, name)

    def test_a_release_waits_for_every_check_of_the_app_and_the_engine(self):
        """Each check with inputs of the app, the deckclip in it or the engine is either waited for or in RELEASE_EXEMPT."""
        release = (ROOT / ".github/workflows/release.yml").read_text(encoding="utf-8")
        names = re.findall(r'"(.+?)"', re.search(r"for name in (.+?); do", release, re.S)[1])
        # What scripts/release/package.sh builds into the app, and the engine.
        shipped = (*checks.APP, *checks.DECKCLIP, "DeckSync/")
        sources = [path for path in FILES if any(checks.matches(pattern, path) for pattern in shipped)]
        concerned = set().union(*map(needed, sources))
        waited = {check for check in concerned if re.match(r"    name: (.+)\n", JOBS[check])[1] in names}
        self.assertLessEqual(checks.RELEASE_EXEMPT, concerned,
                             "RELEASE_EXEMPT in scripts/ci/checks.py names a check without inputs of the app, deckclip "
                             "or the engine")
        self.assertEqual(waited, concerned - checks.RELEASE_EXEMPT,
                         "release.yml waits for each check of the app, deckclip or the engine that is not in "
                         "RELEASE_EXEMPT")

    def test_jobs_run_when_chosen(self):
        for check in checks.CHECKS:
            needs = "[changes, app]" if check in checks.NEED_APP else "changes"
            self.assertIn(f"\n    needs: {needs}\n    if: contains(fromJSON(needs.changes.outputs.checks), '{check}')\n",
                          "\n" + JOBS[check])

    def test_jobs_see_their_inputs_only(self):
        for check in checks.CHECKS:
            checkouts = re.findall(r"uses: actions/checkout@.*\n(?:        if: .*\n)?        with:\n((?:          .*\n)+)", JOBS[check])
            self.assertEqual(JOBS[check].count("actions/checkout"), len(checkouts))
            for options in checkouts:
                self.assertEqual(options, (
                    f"          sparse-checkout: ${{{{ fromJSON(needs.changes.outputs.inputs)['{check}'] }}}}\n"
                    "          sparse-checkout-cone-mode: false\n"
                    "          persist-credentials: false\n"))

    def test_files_that_jobs_name_are_their_inputs(self):
        named = defaultdict(set)
        for check in checks.CHECKS:
            for word in re.findall(r"[\w.-]+(?:/[\w.*-]+)+", JOBS[check]):
                named[check] |= {path for path in FILES if checks.matches(word, path)}
            for path in named[check]:
                self.assertTrue(checks.is_input(check, path), f"{check} uses {path}, which is not one of its inputs")
        self.assertTrue(named["swift-fuzz"])


if __name__ == "__main__":
    unittest.main()
