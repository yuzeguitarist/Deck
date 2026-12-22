"""Tests for per-language incremental CodeQL planning:
python3 -m unittest discover -s scripts/ci
"""

from pathlib import Path
import re
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))

import codeql_plan  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = (ROOT / ".github/workflows/codeql.yml").read_text(encoding="utf-8")
JOBS = dict(re.findall(r"^  ([\w-]+):\n((?:(?:    .*)?\n)+)", WORKFLOW.split("\njobs:\n")[1], re.M))


def listed():
    output = subprocess.run(["git", "ls-files", "-z"], cwd=ROOT, check=True, capture_output=True, text=True)
    return output.stdout.split("\0")[:-1]


FILES = listed()


class CodeQLPlanTests(unittest.TestCase):
    def test_python_rust_and_workflow_changes_never_trigger_swift(self):
        self.assertEqual(codeql_plan.select_languages(["scripts/check_layout.py"]).keys(), {"python"})
        self.assertEqual(codeql_plan.select_languages(["deckclip/deckclip/src/main.rs"]).keys(), {"rust"})
        self.assertEqual(codeql_plan.select_languages(["workers/deck-update-proxy/index.js"]).keys(), {"javascript-typescript"})
        self.assertEqual(codeql_plan.select_languages([".github/workflows/docs.yml"]).keys(), {"actions"})
        self.assertEqual(codeql_plan.select_languages(["docs/guide/index.md"]).keys(), set())

    def test_extended_c_cpp_js_actions_and_swift_globs_match(self):
        for path, lang in (
            ("Deck/ThirdParty/foo.cpp", "c-cpp"),
            ("Deck/Core/bar.mm", "c-cpp"),
            ("Deck/Core/bar.hpp", "c-cpp"),
            ("workers/a/app.jsx", "javascript-typescript"),
            ("workers/a/app.cjs", "javascript-typescript"),
            ("workers/a/app.mts", "javascript-typescript"),
            (".github/actions/local/action.yml", "actions"),
        ):
            self.assertIn(lang, codeql_plan.select_languages([path]), path)

    def test_machinery_change_triggers_all_languages(self):
        for path in codeql_plan.MACHINERY:
            self.assertEqual(codeql_plan.select_languages([path]).keys(), codeql_plan.LANGUAGES.keys(), path)

    def test_selection_and_keys_agree_on_swift_build_inputs(self):
        def changed(path):
            before, after = [
                codeql_plan.compute_language_keys([f"100644 blob {blob}\t{path}"], WORKFLOW)
                for blob in ("a", "b")
            ]
            return {lang for lang in before if before[lang] != after[lang]}

        for path, languages in (
            ("scripts/ci/checks.py", {"python"}),
            ("scripts/ci/app_inputs.py", {"python", "swift"}),
            ("Deck/Resources/ai-script.js", {"javascript-typescript"}),
            ("Deck/Resources/Orbit/OrbitIcon.png", set()),
            ("Deck/Resources/Assets.xcassets/Icon.imageset/icon.png", {"swift"}),
            ("Deck/Resources/Localizable.xcstrings", {"swift"}),
            ("Deck/Bridging.h", {"swift", "c-cpp"}),
            ("Deck.xcodeproj/project.pbxproj", {"swift"}),
            ("DeckSync/Sources/DeckSync/Vault.swift", {"swift"}),
            ("scripts/ci/codeql_results.py", set(codeql_plan.LANGUAGES)),
        ):
            self.assertEqual(codeql_plan.select_languages([path]).keys(), languages, path)
            self.assertEqual(changed(path), languages, path)

    def test_swift_changes_trigger_swift_only(self):
        self.assertEqual(codeql_plan.select_languages(["DeckPluginRunner/main.swift"]).keys(), {"swift"})
        self.assertEqual(codeql_plan.select_languages(["Deck/App/AppDelegate.swift"]).keys(), {"swift"})
        self.assertEqual(codeql_plan.select_languages(["DeckSync/Sources/DeckSync/Vault/Vault.swift"]).keys(), {"swift"})

    def test_every_tracked_code_file_maps_to_its_language(self):
        expectations = (
            (".py", "python"),
            (".js", "javascript-typescript"),
            (".mjs", "javascript-typescript"),
            (".ts", "javascript-typescript"),
            (".tsx", "javascript-typescript"),
            (".c", "c-cpp"),
            (".h", "c-cpp"),
            (".m", "c-cpp"),
            (".rs", "rust"),
        )
        for path in FILES:
            if path.endswith(".swift") and path.startswith(("Deck/", "DeckPluginRunner/", "DeckSync/Sources/")):
                self.assertTrue(codeql_plan.is_language_input("swift", path), path)
            for ext, lang in expectations:
                if path.endswith(ext):
                    self.assertTrue(codeql_plan.is_language_input(lang, path), f"{path} not covered by CodeQL {lang}")
            if path.startswith(".github/workflows/") and path.endswith(".yml"):
                self.assertTrue(codeql_plan.is_language_input("actions", path), f"{path} not covered by CodeQL actions")

    def test_schedule_and_dispatch_analyze_all_languages(self):
        for event in ("schedule", "workflow_dispatch"):
            chosen, _ = codeql_plan.choose_languages(event, "")
            self.assertEqual(chosen.keys(), codeql_plan.LANGUAGES.keys())

    def test_workflow_permissions_concurrency_and_sarif_reupload(self):
        header = WORKFLOW.split("\njobs:\n")[0]
        self.assertNotIn("\nconcurrency:\n", header)
        self.assertNotIn("actions: write", JOBS["changes"])
        self.assertIn("actions: write", JOBS["cancel-obsolete"])
        self.assertNotIn("actions/checkout", JOBS["cancel-obsolete"])
        self.assertIn("codeql-${{ github.event_name == 'pull_request'", JOBS["analyze"])
        self.assertIn("-${{ matrix.target.language }}", JOBS["analyze"])
        self.assertIn("codeql-sarif-${{ matrix.target.language }}", JOBS["analyze"])
        self.assertIn("runs-on: ubuntu-latest", JOBS["reupload-sarif"])
        self.assertIn("actions/checkout@", JOBS["reupload-sarif"])
        self.assertIn("github/codeql-action/upload-sarif@", JOBS["reupload-sarif"])
        self.assertIn("github/codeql-action/upload-sarif@", JOBS["wait-adopted"])
        self.assertIn("\n    needs: changes\n", "\n" + JOBS["wait-adopted"])
        self.assertNotIn("needs.analyze.result", JOBS["wait-adopted"])
        self.assertIn("scripts/ci/checks.py", codeql_plan.TRUSTED_SCRIPTS)


if __name__ == "__main__":
    unittest.main()
