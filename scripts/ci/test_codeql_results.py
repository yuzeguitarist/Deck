"""Tests of what is taken out of the results of CodeQL: python3 -m unittest discover -s scripts/ci"""

import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))

import codeql_results  # noqa: E402


def result(uri):
    return {"ruleId": "cpp/integer-multiplication-cast-to-long", "locations": [{"physicalLocation": {"artifactLocation": {"uri": uri}}}]}


class LeaveOutTests(unittest.TestCase):
    def test_only_results_in_code_of_other_projects_go(self):
        ours = [
            result("DeckSync/Sources/DeckPQ/src/slhdsa256f.c"),
            result("Deck/Core/Storage/DeckSQLiteConfig.c"),
            result("upstream/slh_dsa.c"),
            {"ruleId": "without a place"},
        ]
        theirs = [
            result("DeckSync/Sources/DeckPQ/upstream/slhdsa-c/slh_dsa.c"),
            result("file:///home/runner/work/Deck/Deck/DeckSync/Sources/DeckPQ/upstream/mlkem-native/mlkem/mlkem_native.c"),
        ]
        sarif = {"runs": [{"results": [*theirs[:1], *ours, *theirs[1:]]}, {"tool": {}}]}
        left = codeql_results.leave_out(sarif)
        self.assertEqual(left["runs"][0]["results"], ours)
        self.assertEqual(left["runs"][1]["results"], [])

    def test_every_file_of_the_folder_is_rewritten(self):
        with tempfile.TemporaryDirectory() as folder:
            for name in ["cpp.sarif", "other.sarif"]:
                Path(folder, name).write_text(json.dumps({"runs": [{"results": [result("DeckSync/Sources/DeckPQ/upstream/a.c")]}]}))
            codeql_results.main(folder)
            for name in ["cpp.sarif", "other.sarif"]:
                self.assertEqual(json.loads(Path(folder, name).read_text())["runs"][0]["results"], [])

    def test_expected_files_and_compiler_errors_do_not_count_as_extraction(self):
        def notice(kind, uri):
            return {"descriptor": {"id": kind}, "locations": [{"physicalLocation": {"artifactLocation": {"uri": uri}}}]}
        report = {"runs": [{"invocations": [{"toolExecutionNotifications": [
            notice("cli/expected-extracted-files/swift", "Deck/Missing.swift"),
            notice("swift/diagnostics/extraction-errors", "Deck/Missing.swift"),
            notice("swift/diagnostics/successfully-extracted-files", "Deck/View%2BLayout.swift"),
        ]}]}]}
        self.assertEqual(codeql_results.extracted_swift_files(report), {"Deck/View+Layout.swift"})
        with tempfile.TemporaryDirectory() as folder:
            Path(folder, "swift.sarif").write_text(json.dumps(report))
            with self.assertRaisesRegex(SystemExit, "Incomplete Swift extraction"):
                codeql_results.main(folder, "swift")

    def test_a_folder_without_results_is_an_error(self):
        with tempfile.TemporaryDirectory() as folder, self.assertRaises(SystemExit):
            codeql_results.main(folder)


if __name__ == "__main__":
    unittest.main()
