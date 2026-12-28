#!/usr/bin/env python3
"""Check the source layout described in DEVELOPMENT.md: folders, file names, sizes and layers."""

from collections import Counter
from pathlib import Path
import re
import sys


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "Deck"
MAX_LINES = 1000

# A layer uses its own folder and the layers with a lower number.
LAYERS = {"Core": 0, "Support": 1, "Clipboard": 2, "UI": 2, "Features": 3, "App": 4}

# Existing references to a higher layer. Entries are removed, never added.
KNOWN_REFERENCES = {
    "Clipboard/Pasteboard/ClipboardService+Capture.swift": {
        "AppDelegate", "IDEAnchorService", "SteganographyService",
    },
    "Clipboard/Pasteboard/ClipboardService+Paste.swift": {"MainWindowController"},
    "Clipboard/Pasteboard/ClipboardService+SensitiveContent.swift": {"MainWindowController"},
    "Clipboard/Storage/DataStore/DeckDataStore+AppIntents.swift": {"SmartRuleService"},
    "Clipboard/Storage/DataStore/DeckDataStore+GroupSharing.swift": {"DeckViewModel"},
    "Clipboard/Storage/DataStore/DeckDataStore+Mutation.swift": {
        "DeckViewModel", "OCRService", "RuleAction", "ScriptPluginService", "SmartRuleService",
    },
    "Features/Settings/Pages/GeneralSettingsView.swift": {"AppDelegate"},
}

# Folders are named after a subject. These name a kind of code instead.
KIND_FOLDERS = {
    "Base", "Common", "Components", "Controllers", "Extensions", "Helpers", "Managers", "Misc", "Models",
    "Protocols", "Services", "Shared", "Utilities", "Utils", "ViewModels", "Views",
}
# Models read English. Texts for people go through NSLocalizedString.
AI_FOLDERS = ("Core/AI/", "Features/AI/")
HAN = re.compile("[\u4e00-\u9fff]")
LOCALIZED = re.compile(r'(?:NSLocalizedString|\blocalized)\(\s*"(?:\\.|[^"\\\n])*"', re.S)
COMMENT = re.compile(r"(?m)(?<![:\"])//[^\n]*")

VAGUE_TOPICS = {"Additions", "Convenience", "Extensions", "Helpers", "Misc", "Other", "Private", "Utilities", "Utils"}

NOT_CODE = re.compile(r'(#+)".*?"\1|""".*?"""|"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*.*?\*/', re.S)
DECLARATION = re.compile(
    r"^(?:@\w+(?:\([^)\n]*\))?\s+)*((?:(?!extension\b)[a-z]+(?:\(\w+\))?[ ]+)*?)"
    r"(class|struct|enum|protocol|actor|typealias|extension)\s+([\w.]+)", re.M)

# Settings pages pick values and offer actions through the settings menu rather than system pickers
# or menus, and every search entry names a row or section on its page.
SETTINGS_COMPONENTS = re.compile(r"\bSettings(Page|Section|\w*Row|\w*Field)\b")
SETTINGS_BANNED = (
    (re.compile(r"\bPicker\s*\("), "Picker"),
    (re.compile(r"\bMenu\s*[({]"), "Menu"),
    (re.compile(r"\.contextMenu\b"), "contextMenu"),
    (re.compile(r"\.pickerStyle\s*\("), "pickerStyle"),
    (re.compile(r"\.menuStyle\s*\("), "menuStyle"),
    (re.compile(r"\bNSMenu(Item)?\b"), "NSMenu"),
    (re.compile(r"\bNSPopUpButton\b"), "NSPopUpButton"),
    (re.compile(r"\bNSPopover\b"), "NSPopover"),
)
SETTINGS_SEARCH_ENTRY = re.compile(
    r'(?:\.init|SettingsSearchEntry)\(\.(\w+),\s*(?:NSLocalizedString\(|String\(localized:\s*)"((?:\\.|[^"\\])*)"'
)
SETTINGS_PAGE_FILES = {
    "general": ("GeneralSettingsView.swift",),
    "keyboard": ("KeyboardSettingsView.swift",),
    "privacy": ("PrivacySettingsView.swift", "SecuritySettingsSections.swift"),
    "storage": ("StorageSettingsView.swift", "StorageSettingsView+Maintenance.swift"),
    "about": ("AboutSettingsView.swift",),
    "aiAssistant": ("AISettingsView.swift",),
    "smartRules": ("SmartRulesView.swift",),
    "templateLibrary": ("TemplateLibrarySettingsView.swift",),
    "cursorAssistant": ("CursorAssistantSettingsView.swift", "CursorAssistantCustomShortcutRecorderView.swift"),
    "contextAware": ("ContextAwareSettingsView.swift",),
    "scriptPlugins": ("ScriptPluginsSettingsView.swift",),
    "cliBridge": ("CLIBridgeSettingsView.swift",),
    "orbit": ("OrbitSettingsView.swift",),
    "cloudSync": (
        "CloudSyncSettingsView.swift",
        "NearbySyncSettingsSection.swift",
        "PhoneAppSettingsSection.swift",
        "SyncDevicesSettingsSection.swift",
        "RemoteAISettingsSection.swift",
    ),
    "lanSharing": ("LANSharingSettingsView.swift",),
}


def documented(column):
    """Folder names in the first column of the DEVELOPMENT.md table with this heading."""
    text = (ROOT / "DEVELOPMENT.md").read_text(encoding="utf-8")
    table = re.search(r"^\| " + re.escape(column) + r" \|.*\n\|[-| ]+\|\n((?:\|.*\n)+)", text, re.M)
    if table is None:
        raise SystemExit(f"DEVELOPMENT.md has no table headed {column!r}")
    return set(re.findall(r"^\| `(\w+)/` \|", table[1], re.M))


def check_folders(problem):
    for folder, column in ((APP, "Folder in `Deck/`"), (APP / "Features", "Folder in `Deck/Features/`")):
        names = documented(column)
        for entry in sorted(folder.iterdir()):
            if entry.name == ".DS_Store":
                continue
            if not entry.is_dir():
                problem(entry, "belongs in one of the folders here")
            elif entry.name not in names:
                problem(entry, "is not a folder listed in DEVELOPMENT.md")
        for name in sorted(names):
            if not (folder / name).is_dir():
                problem(folder / name, "is listed in DEVELOPMENT.md but does not exist")
    for folder in sorted(path for path in APP.rglob("*") if path.is_dir()):
        if folder.name in KIND_FOLDERS:
            problem(folder, "is named after a kind of code; name it after its subject")
    subjects = {path.name for layer in ("Core", "Features") for path in (APP / layer).iterdir()}
    for folder in sorted((ROOT / "DeckTests/Unit").iterdir()):
        if folder.name != ".DS_Store" and folder.name not in subjects:
            problem(folder, "has no counterpart in Deck/Core or Deck/Features")


def check_name(path, declared, problem):
    """A file is named after a type it declares, or Type+Topic for an extension of Type."""
    stem, _, topic = path.stem.partition("+")
    types = [name for modifiers, kind, name in declared
             if kind != "extension" and not re.search(r"\b(?:file)?private\b", modifiers)]
    extended = {name for _, kind, name in declared if kind == "extension"}
    if topic:
        if stem not in extended:
            problem(path, f"has no extension of {stem}")
        if topic in VAGUE_TOPICS:
            problem(path, f"needs a topic that says more than {topic}")
    elif types and stem not in types:
        problem(path, "is not named after a type it declares: " + ", ".join(types))
    elif not types and extended:
        problem(path, "only extends types; name it Type+Topic.swift")


def check_settings(sources_text, problem):
    """Settings pages avoid system pickers/menus, and every search entry exists on its page."""
    settings_paths = {}
    for path, text in sources_text.items():
        if "Settings" in path.parts or "Settings" in path.name or SETTINGS_COMPONENTS.search(text):
            settings_paths[path.name] = (path, text)

    if len(settings_paths) <= 30:
        problem(APP, f"expected more than 30 settings sources, found {len(settings_paths)}")
        return

    index_entry = settings_paths.get("SettingsSearchIndex.swift")
    if index_entry is None:
        problem(APP, "no settings source named SettingsSearchIndex.swift")
    else:
        index_path, index_text = index_entry
        matches = SETTINGS_SEARCH_ENTRY.findall(index_text)
        if len(matches) <= 50:
            problem(index_path, f"expected more than 50 settings search entries, found {len(matches)}")
        for tab, title in matches:
            files = SETTINGS_PAGE_FILES.get(tab)
            if not files:
                problem(index_path, f"no page files for settings tab {tab}")
                continue
            missing = [name for name in files if name not in settings_paths]
            if missing:
                for name in missing:
                    problem(index_path, f"no settings source named {name}")
                continue
            page = "\n".join(settings_paths[name][1] for name in files)
            if f'"{title}"' not in page:
                problem(index_path, f"settings search entry missing on {tab}: {title}")

    for name in sorted(settings_paths):
        path, text = settings_paths[name]
        stripped = NOT_CODE.sub(lambda match: "\n" * match.group(0).count("\n"), text)
        for number, code_part in enumerate(stripped.splitlines(), start=1):
            for pattern, banned_name in SETTINGS_BANNED:
                if pattern.search(code_part):
                    problem(path, f"line {number} uses {banned_name} instead of the settings menu")


def check_regression_guards(sources_text, problem, pbxproj_text=None):
    """Permanent anti-regression guards for panel paging, paste delivery, preference isolation, and dark app icon."""
    by_name = {path.name: (path, text) for path, text in sources_text.items()}

    def code_only(text):
        return NOT_CODE.sub(lambda match: "\n" * match.group(0).count("\n"), text)

    # Guard 1: Strip visibility must unlock paging (onVisibleChange) before onAppear fires.
    for strip_name in ("VerticalHistoryStripView.swift", "HistoryStripView.swift"):
        entry = by_name.get(strip_name)
        if entry is None:
            problem(APP, f"missing {strip_name} for visibility-order regression guard")
            continue
        path, text = entry
        code_text = code_only(text)
        visible_pos = code_text.find("self.onVisibleChange?")
        appear_pos = code_text.find("self.onAppear?")
        if visible_pos == -1 or appear_pos == -1 or visible_pos > appear_pos:
            problem(path, "must deliver onVisibleChange before onAppear so pagingReadyPublication unlocks first")

    # Guard 2: Cached initial history must not hardcode == Const.pageSize when computing hasMoreData.
    if (entry := by_name.get("DeckDataStore+Loading.swift")) is not None:
        path, text = entry
        code_text = code_only(text)
        if "recentItemsCache.count == Const.pageSize" in code_text:
            problem(path, "must not compare recentItemsCache.count == Const.pageSize; use HistoryViewportPagingPolicy.cachedHasMoreData")
        if "HistoryViewportPagingPolicy.cachedHasMoreData" not in code_text:
            problem(path, "must compute cached hasMoreData via HistoryViewportPagingPolicy.cachedHasMoreData")
        if "adaptiveInitialPresentationPageSize" not in code_text:
            problem(path, "must use adaptiveInitialPresentationPageSize for initial history loads")

    if (entry := by_name.get("DeckDataStore+Presentation.swift")) is not None:
        path, text = entry
        code_text = code_only(text)
        if "adaptiveInitialPresentationPageSize" not in code_text:
            problem(path, "must use adaptiveInitialPresentationPageSize for presentation snapshots and trimming")

    # Guard 3: Automatic paging must use HistoryViewportPagingPolicy and re-evaluate on active/loading/compact transitions.
    if (entry := by_name.get("HistoryListView+ScrollContent.swift")) is not None:
        path, text = entry
        code_text = code_only(text)
        if "HistoryViewportPagingPolicy.evaluateAutomaticPaging" not in code_text:
            problem(path, "must evaluate automatic paging through HistoryViewportPagingPolicy.evaluateAutomaticPaging")
        if re.search(r"guard\s+deferredPagingPublication\s*==\s*publication\s*,", code_text):
            problem(path, "must not gate stripVisibilityChanged solely on deferredPagingPublication == publication")

    if (entry := by_name.get("HistoryListView.swift")) is not None:
        path, text = entry
        code_text = code_only(text)
        for trigger in ("dataStore.isPanelActive", "dataStore.isLoading", "vm.usesCompactRows"):
            if trigger not in code_text:
                problem(path, f"must re-evaluate viewport paging when {trigger} changes")
        if "reevaluateAutomaticPagingIfNeeded" not in code_text:
            problem(path, "must invoke reevaluateAutomaticPagingIfNeeded on panel/loading/compact transitions")

    # Guard 4: Synthetic paste must use private event source + session event tap + modifier release policy.
    if (entry := by_name.get("ClipboardService+Paste.swift")) is not None:
        path, text = entry
        code_text = code_only(text)
        if "CGEventSource(stateID: .combinedSessionState)" in code_text:
            problem(path, "must not use .combinedSessionState for synthetic paste; use .privateState")
        if ".post(tap: .cghidEventTap)" in code_text:
            problem(path, "must not post synthetic paste at .cghidEventTap; use .cgSessionEventTap")
        if "PasteDeliveryGuardCore" not in code_text:
            problem(path, "must coordinate synthetic paste timing and held-modifier checks via PasteDeliveryGuardCore")

    # Guard 5: Returning focus for paste must cooperatively yield activation before activating target app.
    for file_name in ("MainWindowController.swift", "DeckViewModel.swift"):
        entry = by_name.get(file_name)
        if entry is None:
            problem(APP, f"missing {file_name} for cooperative activation guard")
            continue
        path, text = entry
        code_text = code_only(text)
        if re.search(r"\b(?:preApp|app)\??\.activate\s*\(", code_text):
            if "yieldActivation(to:" not in code_text and "activateTargetApplication(" not in code_text:
                problem(path, "must call NSApp.yieldActivation(to:) or activateTargetApplication before activating target app")

    # Guard 6: Panel context menus must guard outside-click / resign-key dismiss via overlay menu tracking.
    entry = by_name.get("PanelMenu.swift")
    if entry is None:
        problem(APP, "missing PanelMenu.swift for context menu overlay guard")
    else:
        path, text = entry
        code_text = code_only(text)
        for hook in ("beginContextMenuOverlay", "endContextMenuOverlay"):
            if hook not in code_text:
                problem(path, f"must call {hook} so context menu clicks cannot prematurely dismiss the panel")

    # Guard 7: UserDefault / DeckUserDefaults (+ extensions), Orbit/PasteQueue observers, and @AppStorage(PrefKey.*) must route through DeckUserDefaults.storage.
    for pref_file in ("UserDefault.swift", "DeckUserDefaults.swift", "PasteQueueService.swift", "OrbitCLIBridgeService.swift"):
        entry = by_name.get(pref_file)
        if entry is None:
            problem(APP, f"missing {pref_file} for preference isolation guard")
            continue
        path, text = entry
        code_text = code_only(text)
        if pref_file in ("UserDefault.swift", "PasteQueueService.swift", "OrbitCLIBridgeService.swift") and "UserDefaults.standard" in code_text:
            problem(path, "must read/write via DeckUserDefaults.storage instead of UserDefaults.standard directly")
        if pref_file == "DeckUserDefaults.swift":
            if "static var storage: UserDefaults" not in code_text:
                problem(path, "must expose DeckUserDefaults.storage backed by MemOptIsolation isolated defaults in DEBUG")
            direct_refs = re.findall(r"\bUserDefaults\.standard\b", code_text)
            if len(direct_refs) > 1:
                problem(path, f"found {len(direct_refs)} direct UserDefaults.standard references; route through DeckUserDefaults.storage")
    for name, (path, text) in sorted(by_name.items()):
        code_text = code_only(text)
        if name.startswith("DeckUserDefaults+") and name.endswith(".swift"):
            if "UserDefaults.standard" in code_text:
                problem(path, "DeckUserDefaults extensions must use storage instead of UserDefaults.standard")
        for match in re.finditer(r"@AppStorage\s*\(([^)]*)\)", code_text):
            args = match.group(1)
            if "PrefKey." in args and "DeckUserDefaults.storage" not in args:
                problem(path, "@AppStorage(PrefKey.*) must pass store: DeckUserDefaults.storage for preference isolation")

    # Guard 8: AppIconView must be appearance-aware and never share a single cachedIcon across Light/Dark.
    if (entry := by_name.get("AppIconView.swift")) is not None:
        path, text = entry
        code_text = code_only(text)
        if "@Environment(\\.colorScheme)" not in code_text:
            problem(path, "must observe @Environment(\\.colorScheme) so the app icon updates for Light and Dark mode")
        if re.search(r"static\s+var\s+cachedIcon\s*:\s*NSImage\?", code_text):
            problem(path, "must not cache a single appearance-agnostic NSImage in cachedIcon")
        if "AppIconAppearanceResolver" not in code_text:
            problem(path, "must resolve and cache light/dark app icons via AppIconAppearanceResolver")

    # Double taps of modifier keys work without any permission.
    for name in ("HotKeyManager.swift", "DoubleTapMonitor.swift", "ModifierDoubleTap.swift"):
        if (entry := by_name.get(name)) is None:
            problem(APP, f"missing {name} for modifier shortcuts")
            continue
        path, text = entry
        code_text = code_only(text)
        if re.search(r"\btapCreate\s*\(", code_text):
            problem(path, "hear modifier keys with EventMonitor: an event tap needs a permission, and macOS notes a vain attempt as a refusal")
        if re.search(r"\bsecondsSinceLastEventType\s*\(", code_text):
            problem(path, "use event timestamps and the presses that DoubleTapMonitor counts: macOS 27 rounds this time to half a second")

    # A question of macOS for the key of the history can stay open for hours (issue 329).
    for path, text in sources_text.items():
        if path.name in ("KeychainKeySource.swift", "ReplicaFile.swift"):
            continue
        code_text = code_only(text)
        if "waitForKey" in code_text:
            problem(path, "suspend with KeychainKeySource.load instead of waiting: macOS may be asking the person for the key")
        if path.name != "SecurityService.swift" and '"com.deck.encryption"' in text:
            problem(path, "take the key of the history from SecurityService.historyKey")
    if (entry := by_name.get("KeychainKeyItems+LoginKeychain.swift")) is None or re.search(r"SecItemUpdate\((?!item\(ownAccount\))", code_only(entry[1])):
        problem(APP / "Core/Security/KeychainKeyItems+LoginKeychain.swift",
                "change only the item of this team: for another one macOS asks the person, whatever the query says")

    # What is copied while macOS asks for the key goes to the history that is open since the start.
    if (entry := by_name.get("AppDelegate.swift")) is None or not re.search(
        r"^    private func initializeApp\(\) \{(?:(?!^    \}).)*^        DeckDataStore\.shared\.setup\(\)", entry[1], re.DOTALL | re.MULTILINE
    ):
        problem(APP / "App/AppDelegate.swift", "open the history at once: a history that opens later does not take the copies made before")

    # Without a shortcut and a menu bar icon, opening the app again is the only way to Deck.
    if (entry := by_name.get("AppDelegate.swift")) is None or "applicationShouldHandleReopen" not in code_only(entry[1]):
        problem(APP / "App/AppDelegate.swift", "show the panel in applicationShouldHandleReopen")

    # Guard 9: Xcode project must render both Default and Dark macOS renditions from deck.icon via ictool.
    if pbxproj_text is None:
        pbxproj_path = ROOT / "Deck.xcodeproj/project.pbxproj"
        if pbxproj_path.exists():
            pbxproj_text = pbxproj_path.read_text(encoding="utf-8")
    if pbxproj_text is not None:
        pbx_path = ROOT / "Deck.xcodeproj/project.pbxproj"
        for required in ("AppIconLight@2x.png", "AppIconDark@2x.png", "--rendition Default", "--rendition Dark", "ictool"):
            if required not in pbxproj_text:
                problem(pbx_path, f"missing {required!r} in app icon build phase for Light/Dark deck.icon renditions")


# The engines that people have on their iPhones. They cannot be changed any more, so no line may go.
PUBLISHED_ENGINES = {"1.0": "53dcc0ee93f884b2d2eb13ea8ab4358c96785c7c"}


def check_sync(link_text, releases_text, problem):
    """Permanent guards for sync with the published Deck for iPhone."""
    link_path = ROOT / "DeckSync/Sources/DeckSync/Nearby/NearbyLink.swift"
    code_text = NOT_CODE.sub(lambda match: "\n" * match.group(0).count("\n"), link_text)
    # From the head of each function that rings to the line with its closing brace.
    for body in re.findall(r"^    (?:\w+ )*func (?:ring|wakeOthers)\(.*?^    \}$", code_text, re.M | re.S):
        if "isResting" in body:
            problem(link_path, "ring also for a device that said to be in front: iOS may have stopped its app since (Spec/Bell.tla, trust)")
    # When a connection begins, and when the other device says that it goes to the background.
    if len(re.findall(r"(?<!func )\bcloseWhenAsleep\(", code_text)) < 2:
        problem(link_path, "close a connection to an app in the background that fell silent: it looks connected for hours (Spec/Bell.tla, keep)")

    listed = dict(line.split()[:2] for line in releases_text.splitlines() if line.strip() and not line.startswith("#"))
    for version, commit in PUBLISHED_ENGINES.items():
        if listed.get(version) != commit:
            problem(ROOT / "DeckSync/Interop/releases", f"must list iPhone {version} with {commit}: people still have that app")


def main():
    problems = []

    def problem(path, message):
        problems.append(f"{path.relative_to(ROOT)}: {message}")

    check_folders(problem)
    sources = sorted(APP.rglob("*.swift"))
    for name, count in Counter(path.name.lower() for path in sources).items():
        if count > 1:
            problem(next(path for path in sources if path.name.lower() == name), "shares its name with another file")

    code, home, texts = {}, {}, {}
    for path in sources:
        text = path.read_text(encoding="utf-8")
        texts[path] = text
        if not text.startswith("// Copyright © "):
            problem(path, "does not start with the copyright line (scripts/add_copyright.py)")
        lines = text.count("\n")
        if lines > MAX_LINES:
            problem(path, f"has {lines} lines; split it by topic (limit {MAX_LINES})")
        if path.relative_to(APP).as_posix().startswith(AI_FOLDERS):
            plain = COMMENT.sub("", LOCALIZED.sub("", text)).replace("潘禹泽", "")
            for line in (line.strip() for line in plain.splitlines() if HAN.search(line)):
                problem(path, f"has a text that is neither English nor localized: {line[:80]}")
        code[path] = NOT_CODE.sub(" ", text)
        declared = DECLARATION.findall(code[path])
        check_name(path, declared, problem)
        for modifiers, kind, name in declared:
            if kind != "extension" and not re.search(r"\b(?:file)?private\b", modifiers):
                home.setdefault(name, set()).add(path.relative_to(APP).parts[0])

    unused = {(file, name) for file, names in KNOWN_REFERENCES.items() for name in names}
    for path in sources:
        relative = path.relative_to(APP)
        layer = relative.parts[0]
        if layer not in LAYERS:
            continue
        for name in sorted(set(re.findall(r"\b[A-Z]\w+", code[path])) & home.keys()):
            owners = home[name]
            if layer in owners or min(LAYERS.get(owner, 0) for owner in owners) < LAYERS[layer]:
                continue
            if name in KNOWN_REFERENCES.get(relative.as_posix(), ()):
                unused.discard((relative.as_posix(), name))
            else:
                problem(path, f"uses {name} from Deck/{min(owners)}, a layer {layer} must not depend on")
    for file, name in sorted(unused):
        problem(APP / file, f"no longer uses {name}; remove it from KNOWN_REFERENCES in scripts/check_layout.py")

    check_settings(texts, problem)
    check_regression_guards(texts, problem)
    check_sync(
        (ROOT / "DeckSync/Sources/DeckSync/Nearby/NearbyLink.swift").read_text(encoding="utf-8"),
        (ROOT / "DeckSync/Interop/releases").read_text(encoding="utf-8"), problem)

    for line in problems:
        print(line, file=sys.stderr)
    if problems:
        print(f"Source layout check failed with {len(problems)} finding(s). See DEVELOPMENT.md.", file=sys.stderr)
        return 1
    print(f"Source layout check passed ({len(sources)} Swift files).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
