"""Tests of the choice of checks, content keys, sharding and workflow invariants:
python3 -m unittest discover -s scripts/ci
"""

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
        for pattern in sorted({
            it for patterns in (*checks.CHECKS.values(), checks.MACHINERY, checks.UNUSED, checks.CHOICE_CONTENT_INPUTS)
            for it in patterns
        }):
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

    def test_machinery_needs_every_check_before_key_refinement(self):
        for path in checks.MACHINERY:
            self.assertEqual(checks.select([path]).keys(), checks.CHECKS.keys())

    def test_refine_machinery_only_does_not_drop_checks_when_checks_py_changed(self):
        entries = checks.ls_tree("HEAD")
        head_keys = checks.compute_check_keys(entries, WORKFLOW)
        selected = checks.select(["scripts/ci/checks.py"])
        refined = checks.refine_machinery_only(selected, ["scripts/ci/checks.py"], head_keys, "HEAD")
        self.assertEqual(refined.keys(), checks.CHECKS.keys())

    def test_unit_tests_ignores_non_core_app_views(self):
        self.assertNotIn("unit-tests", checks.select(["Deck/Features/Panel/PanelWindow.swift"]))
        self.assertIn("unit-tests", checks.select(["Deck/Core/Text/MarkdownStream.swift"]))
        self.assertIn("unit-tests", checks.select(["Deck/Features/Plugins/ScriptPluginService+ExampleScripts.swift"]))

    def test_ai_providers_matches_every_file_in_run_scripts(self):
        for script in ("DeckTests/Integration/AIProviders/run.sh", "DeckTests/Integration/Agents/run.sh"):
            text = (ROOT / script).read_text(encoding="utf-8")
            swift_paths = re.findall(r"(?:Deck|DeckTests)/[\w./+-]+\.swift", text)
            self.assertTrue(swift_paths, script)
            for path in swift_paths:
                scenario = "agents" if "/Agents/" in script else "providers"
                self.assertIn(scenario, checks.affected_scenarios("ai-providers", path), path)
                self.assertTrue(checks.is_direct_input("ai-providers", path), f"{path} from {script} missing from ai-providers")
        self.assertNotIn("ai-providers", checks.select(["Deck/Features/AI/Chat/Window/AIChatWindowController.swift"]))

    def test_orbit_bridge_runs_with_its_inputs_in_unit_tests(self):
        script = "DeckTests/Integration/Orbit/run.sh"
        self.assertIn(f"run: sh {script}", JOBS["unit-tests"])
        self.assertTrue(any(checks.matches(pattern, script) for pattern in checks.CHOICE_CONTENT_INPUTS))
        paths = re.findall(r"(?:Deck|DeckTests)/[\w./+-]+\.swift", (ROOT / script).read_text(encoding="utf-8"))
        self.assertTrue(paths)
        for path in (script, *paths):
            self.assertTrue(checks.is_direct_input("unit-tests", path), path)
            self.assertIn("orbit", checks.affected_scenarios("unit-tests", path), path)

    def test_swift_fuzz_matches_every_file_in_run_script(self):
        text = (ROOT / "verification/swift-fuzz/run.sh").read_text(encoding="utf-8")
        patterns = re.findall(r"(?:Deck|verification)/[\w./*+-]+\.swift", text)
        self.assertTrue(patterns)
        for pattern in patterns:
            matched = [path for path in FILES if checks.matches(pattern, path)]
            self.assertTrue(matched, pattern)
            for path in matched:
                self.assertTrue(checks.is_direct_input("swift-fuzz", path), f"{path} missing from swift-fuzz")


class PullRequestScopeTests(unittest.TestCase):
    def plan(self, *paths):
        reasons = checks.select(paths)
        keys = dict.fromkeys(reasons, "full")
        scopes = checks.scope_pr(reasons, keys, paths)
        return reasons.keys(), scopes, keys

    def test_history_and_chat_edits_union_their_scenarios(self):
        history = "Deck/Core/Panel/HistoryWheelDelta.swift"
        chat = "Deck/Features/AI/Chat/Transcript/AIChatText.swift"
        jobs, scopes, keys = self.plan(history, chat)
        self.assertIn("app", jobs)
        self.assertNotIn("deckclip-with-app", jobs)
        self.assertEqual(scopes, {
            "storage-and-settings": ["history-strip", "panel"], "chat-and-sync": ["ai-chat"],
            "unit-tests": ["unit"],
        })
        other = self.plan("Deck/App/Checks/SettingsWindowCheck.swift")[2]
        self.assertNotEqual(keys["storage-and-settings"], "full")
        self.assertNotEqual(keys["storage-and-settings"], other["storage-and-settings"])
        self.assertEqual(self.plan(chat, history)[2], keys)

    def test_history_strip_layout_also_affects_cloud_source_icons(self):
        _, scopes, _ = self.plan("Deck/Features/Panel/History/HistoryStripView.swift")
        self.assertEqual(scopes["chat-and-sync"], ["cloud-sync"])
        self.assertEqual(scopes["storage-and-settings"], ["history-strip", "panel"])

    def test_storage_change_checks_the_folder_choice_and_settings_page(self):
        _, scopes, _ = self.plan("Deck/Features/Settings/Pages/StorageSettingsView.swift")
        self.assertEqual(scopes["storage-and-settings"], ["panel", "settings"])

    def test_card_consumers_include_cloud_source_icons_and_pasteboard_drag(self):
        for name in ("HorizontalHistoryCardView+Layout.swift", "ClipItemNativeDragHelper.swift"):
            jobs, scopes, _ = self.plan("Deck/Features/Panel/Cards/" + name)
            self.assertLessEqual({"app", "storage-and-settings", "chat-and-sync"}, jobs)
            self.assertEqual(scopes["chat-and-sync"], ["cloud-sync"])
            self.assertEqual(scopes["storage-and-settings"], ["history-strip", "panel", "pasteboard-fallback"])

    def test_shared_unknown_and_machinery_changes_keep_integration_coverage(self):
        for path in ("Deck/Features/AI/Chat/Composer/AIChatAttachment.swift", "Deck/Core/Storage/New.swift",
                     "Deck/UI/Settings/SettingsMenuModel.swift", "Deck/Features/AI/Settings/AIModelChoiceRow.swift",
                     "Deck/Features/CLI/DeckClipSocketService.swift", "Deck/Features/CloudSync/CloudSyncService.swift",
                     "Deck/Core/Panel/HistoryViewportPagingPolicy.swift", "Deck/NewFeature/Future.swift", "Config/Deck.xcconfig", *checks.MACHINERY):
            jobs, scopes, keys = self.plan("Deck/App/Checks/SettingsWindowCheck.swift", path)
            self.assertLessEqual(checks.NEED_APP, jobs)
            for job in checks.NEED_APP:
                self.assertNotIn(job, scopes)
                self.assertEqual(keys[job], "full")

    def test_models_keep_their_controls_and_cannot_certify_the_full_suite(self):
        with mock.patch.object(Path, "read_text", return_value="EXTENDS Naturals"):
            _, scopes, keys = self.plan("DeckSync/Spec/PersonalSync.tla", "DeckSync/Spec/Vault-three.cfg")
        self.assertEqual(scopes["sync-models"], ["PersonalSync", "Vault"])
        self.assertNotEqual(keys["sync-models"], "full")
        shards = checks.build_sync_model_shards(checks.ls_tree(), scopes["sync-models"])
        self.assertCountEqual(
            [cfg for shard in shards for cfg in shard["configs"].split()],
            [Path(p).name for p in FILES if p.startswith(("DeckSync/Spec/PersonalSync-", "DeckSync/Spec/Vault-"))
             and p.endswith(".cfg")],
        )
        for path in ("DeckSync/Spec/check", "DeckSync/Spec/Deleted.cfg", "verification/tla/resolve-tlc", "scripts/ci/checks.py"):
            self.assertNotIn("sync-models", self.plan("DeckSync/Spec/Vault-three.cfg", path)[1])
        with mock.patch.object(Path, "read_text", return_value="EXTENDS PersonalSync"):
            self.assertNotIn("sync-models", self.plan("DeckSync/Spec/PersonalSync.tla")[1])

    def test_cli_changes_still_need_the_app(self):
        jobs, _, _ = self.plan("deckclip/deckclip/src/main.rs")
        self.assertLessEqual({"deckclip-with-app", "app", "rust-tests"}, jobs)
        self.assertNotIn("chat-and-sync", jobs)
        self.assertNotIn("storage-and-settings", jobs)

    def test_workflow_consumes_each_scenario(self):
        for job, scenarios in checks.SCENARIOS.items():
            if job != "deckclip-with-app":
                self.assertEqual(set(re.findall(r"contains\(fromJSON\(needs.changes.outputs.scenarios\), '([^']+)'\)", JOBS[job])), scenarios)


class ContentKeyTests(unittest.TestCase):
    def test_no_unresolved_yaml_aliases_in_job_blocks(self):
        for job_id, block in JOBS.items():
            self.assertIsNone(re.search(r":\s*\*[\w-]+", block), f"Job {job_id} uses a YAML alias not resolved by parse_workflow")

    def test_editing_workflow_permissions_invalidates_keys_and_refinement(self):
        entries = checks.ls_tree("HEAD")
        before = checks.compute_check_keys(entries, WORKFLOW)
        for replacement in ("permissions: {}\n", "permissions:\n  contents: none\n"):
            modified = WORKFLOW.replace("permissions:\n  contents: read\n", replacement, 1)
            after = checks.compute_check_keys(entries, modified)
            self.assertNotEqual(before["workers"], after["workers"], replacement)
            self.assertNotEqual(before["app"], after["app"], replacement)
            with mock.patch.object(checks, "git_show", return_value=WORKFLOW), mock.patch.object(checks, "ls_tree", return_value=entries):
                refined = checks.refine_machinery_only(checks.select([checks.WORKFLOW_PATH]), [checks.WORKFLOW_PATH], after, "base")
                self.assertIn("workers", refined, replacement)
                self.assertIn("app", refined, replacement)

    def test_editing_unrelated_job_changes_only_that_jobs_key(self):
        entries = checks.ls_tree("HEAD")
        before = checks.compute_check_keys(entries, WORKFLOW)
        modified = WORKFLOW.replace("node-version: '24'", "node-version: '25'")
        after = checks.compute_check_keys(entries, modified)
        self.assertNotEqual(before["workers"], after["workers"])
        self.assertEqual(before["app"], after["app"])
        self.assertEqual(before["unit-tests"], after["unit-tests"])
        self.assertEqual(before["sync-models"], after["sync-models"])

    def test_editing_rust_build_env_invalidates_rust_build_key(self):
        entries = checks.ls_tree("HEAD")
        before = checks.compute_check_keys(entries, WORKFLOW)
        modified = WORKFLOW.replace("RUSTFLAGS: -D warnings", "RUSTFLAGS: -D clippy::all")
        after = checks.compute_check_keys(entries, modified)
        self.assertNotEqual(before["rust-clippy"], after["rust-clippy"])
        self.assertNotEqual(before["rust-build"], after["rust-build"])
        self.assertNotEqual(before["rust-tests"], after["rust-tests"])

    def test_editing_app_job_invalidates_app_and_need_app_checks(self):
        entries = checks.ls_tree("HEAD")
        before = checks.compute_check_keys(entries, WORKFLOW)
        modified = WORKFLOW.replace("COMPILER_INDEX_STORE_ENABLE=NO", "COMPILER_INDEX_STORE_ENABLE=YES", 1)
        after = checks.compute_check_keys(entries, modified)
        self.assertNotEqual(before["app"], after["app"])
        for check in checks.NEED_APP:
            self.assertNotEqual(before[check], after[check], check)
        self.assertEqual(before["rust-tests"], after["rust-tests"])

    def test_choice_of_checks_key_ignores_existing_file_content_edits(self):
        entries = checks.ls_tree("HEAD")
        before = checks.compute_check_keys(entries, WORKFLOW)
        mutated = [
            re.sub(r"[0-9a-f]{40}", "f" * 40, entry, count=1) if entry.endswith("\tREADME.md") else entry
            for entry in entries
        ]
        after = checks.compute_check_keys(mutated, WORKFLOW)
        self.assertEqual(before["choice-of-checks"], after["choice-of-checks"])
        added = [*entries, f"100644 blob {'a' * 40}\tNEW_UNTRACKED_PATH.txt"]
        self.assertNotEqual(before["choice-of-checks"], checks.compute_check_keys(added, WORKFLOW)["choice-of-checks"])

    def test_fuzz_modes_produce_distinct_keys(self):
        entries = checks.ls_tree("HEAD")
        pr_keys = checks.compute_check_keys(entries, WORKFLOW, mode="pr")
        long_keys = checks.compute_check_keys(entries, WORKFLOW, mode="long")
        self.assertNotEqual(pr_keys["swift-fuzz"], long_keys["swift-fuzz"])
        self.assertNotEqual(pr_keys["deckclip-fuzz"], long_keys["deckclip-fuzz"])
        self.assertEqual(pr_keys["app"], long_keys["app"])


class SyncModelShardTests(unittest.TestCase):
    def test_all_configs_covered_without_overlap_and_handles_no_hyphen_cfg(self):
        entries = checks.ls_tree("HEAD")
        shards = checks.build_sync_model_shards(entries)
        self.assertEqual(len(shards), len({shard["name"] for shard in shards}))
        for cfg in ("PersonalSync-two.cfg", "PersonalSync-three.cfg", "Direct-restores.cfg", "Relay-one.cfg", "Relay-two.cfg", "Switch-forgery.cfg", "Vault-three.cfg"):
            self.assertIn(cfg, [shard["configs"] for shard in shards])
        covered = [cfg for shard in shards for cfg in shard["configs"].split()]
        expected = sorted(p.rsplit("/", 1)[1] for p in FILES if p.startswith("DeckSync/Spec/") and p.endswith(".cfg"))
        self.assertEqual(sorted(covered), expected)
        self.assertEqual(len(covered), len(set(covered)))

        with_extra = [*entries, f"100644 blob {'b' * 40}\tDeckSync/Spec/Switch.cfg"]
        shards2 = dict((s["name"], s["configs"].split()) for s in checks.build_sync_model_shards(with_extra))
        self.assertIn("Switch.cfg", shards2["Switch"])


class EventTests(unittest.TestCase):
    everything = checks.CHECKS.keys() - {checks.NEEDS_CHANGE}

    def test_requests(self):
        self.assertEqual(checks.choose("workflow_dispatch", "", "all")[0].keys(), self.everything)
        self.assertEqual(checks.choose("workflow_dispatch", "", "proofs")[0].keys(), {"proofs"})
        self.assertEqual(checks.choose("workflow_dispatch", "", "chat-and-sync")[0].keys(), {"app", "chat-and-sync"})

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
        expected_jobs = ["changes", "cancel-obsolete", "await-app"]
        for check in checks.CHECKS:
            if check == "sync-models":
                expected_jobs.append("sync-models-shard")
            expected_jobs.append(check)
        expected_jobs.extend(["report-swift-fuzz", "report-deckclip-fuzz", "result"])
        self.assertEqual(list(JOBS), expected_jobs)
        self.assertEqual(
            re.findall(r"^          - (\S+)$", WORKFLOW.split("\npermissions:")[0], re.M),
            ["all", *(check for check in checks.CHECKS if check != checks.NEEDS_CHANGE)],
        )
        self.assertEqual(re.findall(r"^      - (\S+)$", JOBS["result"], re.M), ["changes", "await-app", *checks.CHECKS])

    def test_actions_write_is_isolated_to_no_checkout_cancel_job(self):
        self.assertNotIn("actions: write", JOBS["changes"])
        self.assertIn("actions: write", JOBS["cancel-obsolete"])
        self.assertNotIn("actions/checkout", JOBS["cancel-obsolete"])
        self.assertIn("github.event.pull_request.head.repo.full_name == github.repository", JOBS["cancel-obsolete"])

    def test_no_workflow_level_concurrency_and_every_check_has_job_concurrency(self):
        header = WORKFLOW.split("\njobs:\n")[0]
        self.assertNotIn("\nconcurrency:\n", header)
        for job_id in ("changes", *(c for c in checks.CHECKS if c != "sync-models"), "sync-models-shard"):
            self.assertIn("\n    concurrency:\n", "\n" + JOBS[job_id], job_id)
            self.assertIn("cancel-in-progress: true", JOBS[job_id], job_id)
        for job_id in ("cancel-obsolete", "await-app", "sync-models", "result"):
            self.assertNotIn("\n    concurrency:\n", "\n" + JOBS[job_id], job_id)

    def test_a_release_waits_for_jobs_that_exist(self):
        release = (ROOT / ".github/workflows/release.yml").read_text(encoding="utf-8")
        names = re.findall(r'"(.+?)"', re.search(r"--verify-release \\\n((?:[ ]+\".+?\"(?: \\)?\n)+)", release)[1])
        self.assertIn("App build", names)
        for name in names:
            self.assertTrue(name == "Git hygiene" or f"\n    name: {name}\n" in WORKFLOW, name)

    def test_a_release_waits_for_every_check_of_the_app_and_the_engine(self):
        """Each check with inputs of the app, the deckclip in it or the engine is either waited for or in RELEASE_EXEMPT."""
        release = (ROOT / ".github/workflows/release.yml").read_text(encoding="utf-8")
        names = re.findall(r'"(.+?)"', re.search(r"--verify-release \\\n((?:[ ]+\".+?\"(?: \\)?\n)+)", release)[1])
        shipped = (*checks.APP, *checks.DECKCLIP, "DeckSync/")
        sources = [path for path in FILES if any(checks.matches(pattern, path) for pattern in shipped)]
        concerned = set().union(*map(needed, sources))
        waited = {check for check in concerned if re.match(r"    name: (.+)\n", JOBS[check])[1] in names}
        self.assertLessEqual(
            checks.RELEASE_EXEMPT, concerned,
            "RELEASE_EXEMPT in scripts/ci/checks.py names a check without inputs of the app, deckclip or the engine",
        )
        self.assertEqual(
            waited, concerned - checks.RELEASE_EXEMPT,
            "release.yml waits for each check of the app, deckclip or the engine that is not in RELEASE_EXEMPT",
        )

    def test_jobs_run_when_chosen(self):
        for check in checks.CHECKS:
            if check in checks.NEED_APP:
                self.assertIn("\n    needs: [changes, app, await-app]\n", "\n" + JOBS[check], check)
                self.assertIn(f"contains(fromJSON(needs.changes.outputs.run), '{check}')", JOBS[check], check)
            elif check == "sync-models":
                self.assertIn("\n    needs: [changes, sync-models-shard]\n", "\n" + JOBS[check], check)
                self.assertIn("contains(fromJSON(needs.changes.outputs.run), 'sync-models')", JOBS[check], check)
                self.assertIn("contains(fromJSON(needs.changes.outputs.run), 'sync-models')", JOBS["sync-models-shard"])
            else:
                self.assertIn(
                    f"\n    needs: changes\n    if: contains(fromJSON(needs.changes.outputs.run), '{check}')\n",
                    "\n" + JOBS[check],
                    check,
                )

    def test_jobs_see_their_inputs_only(self):
        for check in checks.CHECKS:
            job_block = JOBS["sync-models-shard"] if check == "sync-models" else JOBS[check]
            checkouts = re.findall(r"uses: actions/checkout@.*\n(?:        if: .*\n)?        with:\n((?:          .*\n)+)", job_block)
            self.assertEqual(job_block.count("actions/checkout"), len(checkouts))
            for options in checkouts:
                self.assertEqual(options, (
                    f"          sparse-checkout: ${{{{ fromJSON(needs.changes.outputs.inputs)['{check}'] }}}}\n"
                    "          sparse-checkout-cone-mode: false\n"
                    "          persist-credentials: false\n"))

    def test_files_that_jobs_name_are_their_inputs(self):
        named = defaultdict(set)
        for check in checks.CHECKS:
            job_block = JOBS["sync-models-shard"] if check == "sync-models" else JOBS[check]
            for word in re.findall(r"[\w.-]+(?:/[\w.*-]+)+", job_block):
                named[check] |= {path for path in FILES if checks.matches(word, path)}
            for path in named[check]:
                self.assertTrue(checks.is_input(check, path), f"{check} uses {path}, which is not one of its inputs")
        self.assertTrue(named["swift-fuzz"])

    def test_swift_fuzz_runs_on_linux(self):
        self.assertIn("\n    runs-on: ubuntu-latest\n", "\n" + JOBS["swift-fuzz"])


if __name__ == "__main__":
    unittest.main()
