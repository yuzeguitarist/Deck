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


class RegressionGuardRulesTests(unittest.TestCase):
    def setUp(self):
        self.sources = {
            path: path.read_text(encoding="utf-8")
            for path in sorted(check_layout.APP.rglob("*.swift"))
        }
        self.pbxproj = (check_layout.ROOT / "Deck.xcodeproj/project.pbxproj").read_text(encoding="utf-8")

    def _run(self, sources=None, pbxproj=None):
        problems = []
        check_layout.check_regression_guards(
            self.sources if sources is None else sources,
            lambda path, msg: problems.append(f"{path.name}: {msg}"),
            pbxproj_text=self.pbxproj if pbxproj is None else pbxproj,
        )
        return problems

    def test_current_sources_pass_regression_guards(self):
        self.assertEqual(self._run(), [])

    def test_sync_with_a_published_iphone_app(self):
        root = check_layout.ROOT
        link = (root / "DeckSync/Sources/DeckSync/Nearby/NearbyLink.swift").read_text(encoding="utf-8")
        releases = (root / "DeckSync/Interop/releases").read_text(encoding="utf-8")

        def problems(link, releases):
            found = []
            check_layout.check_sync(link, releases, lambda _, message: found.append(message))
            return found

        self.assertEqual(problems(link, releases), [])
        # As it was on 90e2941b.
        mistake = """    private func ring(forChanges: Bool) async {
        let awake = others.filter { $0.value.routes.values.contains { !$0.isResting } }
        await finders[.bluetooth]?.ring(except: Set(awake.keys), forChanges: forChanges)
    }
"""
        self.assertIn("said to be in front", problems(link + mistake, releases)[0])
        self.assertIn("fell silent", problems(link.replace("closeWhenAsleep(id,", "ignore(id,"), releases)[0])
        self.assertIn("still have that app", problems(link, "# none\n")[0])

    def test_modifier_listener_needs_no_permission_and_does_not_guess(self):
        monitor = check_layout.APP / "Features/HotKeys/DoubleTapMonitor.swift"
        for regression, diagnostic in (
            ("let elapsed = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)", "half a second"),
            ("let tap = CGEvent.tapCreate(tap: .cgSessionEventTap)", "EventMonitor"),
        ):
            with self.subTest(regression=regression):
                mutated = dict(self.sources)
                mutated[monitor] = regression
                self.assertTrue(any(diagnostic in message for message in self._run(mutated)))

    def test_nothing_waits_for_the_key_of_the_history(self):
        for name, regression, diagnostic in (
            ("Clipboard/Storage/BlobStorage.swift", "let key = try SecurityService.historyKey.waitForKey().get()", "suspend with"),
            ("Clipboard/Storage/BlobStorage.swift", 'let service = "com.deck.encryption"', "SecurityService.historyKey"),
            ("Core/Security/KeychainKeyItems+LoginKeychain.swift", "SecItemUpdate(item(account), attributes)", "change only the item"),
        ):
            with self.subTest(regression=regression):
                mutated = dict(self.sources)
                mutated[check_layout.APP / name] = regression
                self.assertTrue(any(diagnostic in message for message in self._run(mutated)))

    def test_the_history_opens_without_waiting_for_its_key(self):
        delegate = check_layout.APP / "App/AppDelegate.swift"
        mutated = dict(self.sources)
        mutated[delegate] = mutated[delegate].replace("\n        DeckDataStore.shared.setup()\n        if DeckUserDefaults", """
        Task {
            _ = await SecurityService.prepareKey()
            DeckDataStore.shared.setup()
        }
        if DeckUserDefaults""")
        self.assertNotEqual(mutated[delegate], self.sources[delegate])
        self.assertTrue(any("open the history at once" in message for message in self._run(mutated)))

    def test_opening_the_app_again_must_be_answered(self):
        delegate = check_layout.APP / "App/AppDelegate.swift"
        mutated = dict(self.sources)
        mutated[delegate] = mutated[delegate].replace("applicationShouldHandleReopen", "applicationShouldIgnoreReopen")
        self.assertTrue(any("applicationShouldHandleReopen" in message for message in self._run(mutated)))

    def test_catches_strip_on_appear_before_on_visible_change(self):
        for strip_name in ("VerticalHistoryStripView.swift", "HistoryStripView.swift"):
            mutated = dict(self.sources)
            target = next(p for p in mutated if p.name == strip_name)
            mutated[target] = mutated[target].replace(
                "if let batchVisible { self.onVisibleChange?(batchVisible) }\n", ""
            ).replace(
                "self.onAppear?(", "self.onAppear?(", 1
            ) + "\nif let batchVisible { self.onVisibleChange?(batchVisible) }\n"
            problems = self._run(mutated)
            self.assertTrue(any("onVisibleChange before onAppear" in p for p in problems), (strip_name, problems))

    def test_catches_a_first_page_of_fixed_size(self):
        mutated = dict(self.sources)
        target = next(p for p in mutated if p.name == "DeckDataStore+Loading.swift")
        mutated[target] = mutated[target].replace("adaptiveInitialPresentationPageSize", "Const.pageSize")
        problems = self._run(mutated)
        self.assertTrue(any("adaptiveInitialPresentationPageSize" in p for p in problems), problems)

    def test_catches_combined_session_state_or_hid_tap_paste(self):
        mutated = dict(self.sources)
        target = next(p for p in mutated if p.name == "ClipboardService+Paste.swift")
        mutated[target] = mutated[target].replace(".privateState", ".combinedSessionState").replace(
            ".cgSessionEventTap", ".cghidEventTap"
        )
        problems = self._run(mutated)
        self.assertTrue(any(".combinedSessionState" in p for p in problems), problems)
        self.assertTrue(any(".cghidEventTap" in p for p in problems), problems)

    def test_catches_unyielded_target_activation(self):
        mutated = dict(self.sources)
        target = next(p for p in mutated if p.name == "DeckViewModel.swift")
        mutated[target] = mutated[target].replace(
            "MainWindowController.shared.activateTargetApplication(app, forPasteDelivery: true)",
            "app.activate(options: [.activateAllWindows])",
        )
        problems = self._run(mutated)
        self.assertTrue(any("yieldActivation" in p for p in problems), problems)

    def test_catches_missing_context_menu_overlay_guard(self):
        for menu_name in ("PanelMenu.swift",):
            mutated = dict(self.sources)
            target = next(p for p in mutated if p.name == menu_name)
            mutated[target] = mutated[target].replace("beginContextMenuOverlay", "noop")
            problems = self._run(mutated)
            self.assertTrue(any("beginContextMenuOverlay" in p for p in problems), (menu_name, problems))

    def test_catches_unisolated_user_default_write(self):
        mutated = dict(self.sources)
        target = next(p for p in mutated if p.name == "UserDefault.swift")
        mutated[target] = mutated[target].replace("DeckUserDefaults.storage", "UserDefaults.standard")
        problems = self._run(mutated)
        self.assertTrue(any("DeckUserDefaults.storage" in p for p in problems), problems)

    def test_catches_unisolated_app_storage_pref_key(self):
        mutated = dict(self.sources)
        target = next(p for p in mutated if p.name == "AISettingsView.swift")
        mutated[target] = mutated[target].replace(", store: DeckUserDefaults.storage", "")
        problems = self._run(mutated)
        self.assertTrue(any("@AppStorage(PrefKey.*)" in p for p in problems), problems)

    def test_catches_single_static_app_icon_cache_or_missing_color_scheme(self):
        mutated = dict(self.sources)
        target = next(p for p in mutated if p.name == "AppIconView.swift")
        mutated[target] = mutated[target].replace("@Environment(\\.colorScheme)", "") + "\nprivate static var cachedIcon: NSImage?\n"
        problems = self._run(mutated)
        self.assertTrue(any("colorScheme" in p for p in problems), problems)
        self.assertTrue(any("cachedIcon" in p for p in problems), problems)

    def test_catches_missing_dark_icon_ictool_phase(self):
        mutated_pbx = self.pbxproj.replace("AppIconDark@2x.png", "removed")
        problems = self._run(pbxproj=mutated_pbx)
        self.assertTrue(any("AppIconDark@2x.png" in p for p in problems), problems)


if __name__ == "__main__":
    unittest.main()
