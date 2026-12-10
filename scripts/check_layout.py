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
        "AppDelegate", "IDEAnchorService", "LinkMetadataService", "SteganographyKeyStore", "SteganographyService",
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

    for line in problems:
        print(line, file=sys.stderr)
    if problems:
        print(f"Source layout check failed with {len(problems)} finding(s). See DEVELOPMENT.md.", file=sys.stderr)
        return 1
    print(f"Source layout check passed ({len(sources)} Swift files).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
