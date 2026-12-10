"""Tests for scripts/check_layout.py (including settings source rules):
python3 -m unittest scripts/test_check_layout.py
"""

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))

import check_layout  # noqa: E402


class SettingsLayoutRulesTests(unittest.TestCase):
    def setUp(self):
        self.sources = {
            path: path.read_text(encoding="utf-8")
            for path in sorted(check_layout.APP.rglob("*.swift"))
        }

    def test_current_settings_sources_pass(self):
        problems = []
        check_layout.check_settings(self.sources, lambda path, msg: problems.append(f"{path.name}: {msg}"))
        self.assertEqual(problems, [])

    def test_catches_banned_picker_even_after_url_literal_and_ignores_block_comments(self):
        mutated = dict(self.sources)
        target = next(p for p in mutated if p.name == "GeneralSettingsView.swift")
        mutated[target] = (
            mutated[target]
            + '\n/* Picker("commented", selection: $x) {} */\n'
            + 'let u = "https://example.com"; let bad = Picker("x", selection: $y) {}\n'
        )
        problems = []
        check_layout.check_settings(mutated, lambda path, msg: problems.append(f"{path.name}: {msg}"))
        picker_hits = [p for p in problems if "uses Picker" in p]
        self.assertEqual(len(picker_hits), 1, problems)

    def test_catches_missing_search_entry_for_both_init_and_explicit_constructor(self):
        mutated = dict(self.sources)
        idx = next(p for p in mutated if p.name == "SettingsSearchIndex.swift")
        mutated[idx] = (
            mutated[idx]
            + '\n.init(.general, NSLocalizedString("MissingInitEntryXYZ", comment: ""))\n'
            + 'SettingsSearchEntry(.general, NSLocalizedString("MissingCtorEntryXYZ", comment: ""))\n'
        )
        problems = []
        check_layout.check_settings(mutated, lambda path, msg: problems.append(f"{path.name}: {msg}"))
        self.assertTrue(any("MissingInitEntryXYZ" in p for p in problems), problems)
        self.assertTrue(any("MissingCtorEntryXYZ" in p for p in problems), problems)


if __name__ == "__main__":
    unittest.main()
