#!/usr/bin/env python3
"""Decide which checks of .github/workflows/ci.yml a change needs, and reuse verified results.

A check's inputs are declared once in CHECKS and enforced via sparse-checkout. Each check has a
deterministic content key computed from its input tree entries and its workflow job definition:

- If a check's inputs and job definition are unchanged from `base`, it is not needed.
- If a needed check already passed on a trusted run with the exact same content key, it is reused.
- On pull requests, unchanged in-flight jobs on the same PR (whose planner job succeeded) are
  adopted instead of being cancelled and restarted, while obsolete PR runs are reported in
  `cancel-runs` for a no-checkout cancel job with `actions: write`.
"""

from functools import lru_cache
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import history  # noqa: E402
from app_inputs import APP, SYNC_ENGINE  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW_PATH = ".github/workflows/ci.yml"
PLAN_ARTIFACT = "ci-plan"
PLAN_FILENAME = "ci-plan.json"

# Paths from the root of the repository. A folder ends with "/", "*" stands for a part of a name, "**/" for any folder.
DECKCLIP = [
    "DeckTests/Unit/CLI/Fixtures/handshake.json", "deckclip/Cargo.lock", "deckclip/Cargo.toml", "deckclip/deckclip/",
    "deckclip/deckclip-core/", "deckclip/deckclip-protocol/", "deckclip/rust-toolchain.toml",
]
INPUT_LAYOUT = ["deckclip/deckclip/src/commands/chat/input_layout*.rs"]
SWIFT_FUZZ_SOURCES = [
    "Deck/Core/Support/Float32LittleEndian.swift",
    "Deck/Core/Text/LaTeX*.swift",
    "Deck/Core/Text/MarkdownBlock.swift",
    "Deck/Core/Text/MarkdownCodeFence.swift",
    "Deck/Core/Text/MarkdownLine.swift",
    "Deck/Core/Text/MarkdownStream.swift",
    "Deck/Core/Text/MarkdownTableRow.swift",
]
AI_INTEGRATION_SOURCES = [
    "Deck/Core/AI/",
    "Deck/Features/AI/Accounts/",
    "Deck/Features/AI/Agents/",
    "Deck/Features/AI/Conversations/",
    "Deck/Features/AI/Providers/",
    "Deck/Features/AI/Tools/",
    "DeckTests/Integration/AIProviders/",
    "DeckTests/Integration/Agents/",
]

EVERYTHING = ["**/*"]

# The inputs of each check, which is named after its job.
CHECKS = {
    "choice-of-checks": EVERYTHING,
    "source-layout": [
        "DEVELOPMENT.md", "Deck/", "Deck.xcodeproj/project.pbxproj", "DeckSync/Interop/releases", "DeckSync/Sources/DeckSync/Nearby/NearbyLink.swift",
        "DeckTests/Unit/", "scripts/check_layout.py", "scripts/test_check_layout.py",
    ],
    "release-notes": ["CHANGELOG*.md", "Deck.xcodeproj/project.pbxproj", "releases/", "scripts/release/"],
    "workflow-lint": [".github/actionlint.yaml", ".github/workflows/"],
    "workers": ["workers/"],
    "proofs": ["verification/Invariants.lean", "verification/lean-toolchain", "verification/tla/"],
    "dependency-review": EVERYTHING,
    "dependency-advisories": [
        "**/Cargo.lock", "**/Package.resolved", "**/npm-shrinkwrap.json", "**/package-lock.json", "**/requirements.txt",
        "Deck/ThirdParty/sqlite-vec/sqlite-vec.h", "scripts/dependency_audit.sh",
    ],
    "app": APP,
    "storage-and-settings": APP,
    "chat-and-sync": APP,
    "deckclip-with-app": APP + DECKCLIP + ["DeckTests/Integration/CLI/"],
    "unit-tests": [
        "Config/", "Deck.xcodeproj/", "Deck/Core/", "DeckAgent/", "DeckPluginRunner/",
        "Deck/Features/Plugins/ScriptPluginService+ExampleScripts.swift",
        "Deck/Features/Orbit/OrbitCLIBridgeService.swift", "DeckTests/Integration/Orbit/",
        "DeckTests/Unit/", *SYNC_ENGINE,
    ],
    "ai-providers": AI_INTEGRATION_SOURCES,
    "sync-engine": SYNC_ENGINE + ["DeckSync/Interop/", "DeckSync/Tests/"],
    "sync-models": ["DeckSync/Spec/", "verification/tla/resolve-tlc"],
    "sync-upstream": ["DeckSync/Sources/DeckPQ/upstream/"],
    "swift-fuzz": [*SWIFT_FUZZ_SOURCES, "verification/fuzz-finding.sh", "verification/swift-fuzz/"],
    "rust-formatting": DECKCLIP,
    "rust-clippy": DECKCLIP,
    "rust-build": DECKCLIP,
    "rust-tests": DECKCLIP,
    "deckclip-fuzz": INPUT_LAYOUT + ["deckclip/Cargo.toml", "deckclip/fuzz/", "verification/fuzz-finding.sh"],
    "deckclip-mutants": INPUT_LAYOUT + ["deckclip/Cargo.lock", "deckclip/deckclip/Cargo.toml", "verification/mutants.sh"],
}

# Files that choice-of-checks reads by content (in addition to the tracked file path list).
CHOICE_CONTENT_INPUTS = [
    "scripts/ci/",
    ".github/workflows/ci.yml",
    ".github/workflows/codeql.yml",
    ".github/workflows/release.yml",
    "DeckTests/Integration/AIProviders/run.sh",
    "DeckTests/Integration/Agents/run.sh",
    "DeckTests/Integration/Orbit/run.sh",
    "verification/swift-fuzz/run.sh",
]

# These run the app that the check "app" builds.
NEED_APP = {"storage-and-settings", "chat-and-sync", "deckclip-with-app"}

# Checks that consume scarce macOS runner slots (used by the stale-macOS cancellation guard).
MACOS_CHECKS = frozenset({
    "app", "storage-and-settings", "chat-and-sync", "deckclip-with-app",
    "unit-tests", "ai-providers", "sync-engine",
})

# This compares two commits, so it only runs for a change.
NEEDS_CHANGE = "dependency-review"

# Checks whose result depends on external state or commit-range diffs and must never be reused from history.
NON_REUSABLE = frozenset({"dependency-review", "dependency-advisories"})

# Checks with inputs of the app, the deckclip in it or the engine that "Check that the tests ran" in release.yml does
# not look for. For every other one, the last commit up to the released one that ran it has to have passed it.
RELEASE_EXEMPT = {
    "choice-of-checks",  # It tests the choice of checks, not the app.
    "dependency-review",  # It judges the dependencies that one change adds, not a commit.
    "dependency-advisories",  # Its result changes with the advisories published each day, not with the commit.
    # On main it also runs each night for hours with random inputs, under the same name as its runs with a fixed seed,
    # so the result that a release reads by that name changes with the run it finds, not with the commit.
    "swift-fuzz",
    "deckclip-fuzz",  # As swift-fuzz, and its runs started by hand use random inputs too.
}

# Files that control how CI runs.
MACHINERY_SCRIPTS = (
    "scripts/ci/app_inputs.py",
    "scripts/ci/checks.py",
    "scripts/ci/history.py",
    "scripts/ci/wait_checks.py",
)
MACHINERY = [WORKFLOW_PATH, *MACHINERY_SCRIPTS]

# The other files. docs.yml checks docs/, git-hygiene.yml every file, codeql.yml runs CodeQL.
UNUSED = [
    "*.md", ".githooks/", ".github/FUNDING.yml", ".github/ISSUE_TEMPLATE/", ".gitignore", ".gitleaks.toml",
    "DeckSync/README.md", "benchmarks/", "deckclip/scripts/", "docs/", "legal/", "llms*.txt", "photos/", "press/",
    "scripts/*", "scripts/ci/codeql_*.py", "scripts/ci/test_*.py", "scripts/press-kit/",
    "verification/README.md", "verification/swift-mutants.py",
]

# The schedule in ci.yml that fuzzes for hours. The other one runs every check.
LONG_FUZZ = "0 17 * * *"

JOB_BLOCK_RE = re.compile(r"^  ([\w-]+):\n((?:(?:    .*)?\n)+)", re.M)
JOB_NAME_RE = re.compile(r"^    name:\s*(.+?)\s*$", re.M)


@lru_cache(maxsize=None)
def path_pattern(pattern):
    folder, rest = ("(?:.+/)?", pattern[3:]) if pattern.startswith("**/") else ("", pattern)
    name = "[^/]*".join(map(re.escape, rest.split("*")))
    return re.compile(folder + name + (".+" if rest.endswith("/") else "(?:/.+)?"))


def matches(pattern, path):
    """Whether the path is what the pattern stands for."""
    return path_pattern(pattern).fullmatch(path) is not None


def sparse(pattern):
    """The pattern as Git's sparse checkout takes it, where a leading slash stands for the root of the repository."""
    return pattern if pattern.startswith("**/") else "/" + pattern


@lru_cache(maxsize=None)
def is_direct_input(check, path):
    return any(matches(pattern, path) for pattern in CHECKS[check])


@lru_cache(maxsize=None)
def is_input(check, path):
    return is_direct_input(check, path) or path in MACHINERY


def select(paths):
    """The checks that a change to these paths needs, each with the paths it is needed for."""
    needed = {check: [path for path in paths if is_input(check, path)] for check in CHECKS}
    needed["app"] = needed["app"] or [path for check in NEED_APP for path in needed[check]]
    return {check: found for check, found in needed.items() if found}


def parse_workflow(text):
    """Extract workflow-level permissions/env/defaults, per-job YAML blocks, and job display names."""
    head, _, body = text.partition("\njobs:\n")
    preamble_sections = []
    for section in ("permissions", "env", "defaults"):
        match = re.search(rf"^{section}:[^\n]*\n(?:  .*\n)*", head, re.M)
        if match:
            preamble_sections.append(match.group(0))
    jobs = dict(JOB_BLOCK_RE.findall(body + "\n"))
    names = {}
    for job_id, block in jobs.items():
        match = JOB_NAME_RE.search(block)
        names[job_id] = match.group(1) if match else job_id
    return "\n".join(preamble_sections), jobs, names


def git(*arguments):
    return subprocess.run(["git", *arguments], check=True, capture_output=True, text=True).stdout


def ls_tree(ref="HEAD"):
    return git("ls-tree", "-r", "-z", ref).split("\0")[:-1]


def tree_blobs_for(entries, paths):
    wanted = set(paths)
    blobs = {}
    for entry in entries:
        meta, path = entry.split("\t", 1)
        if path in wanted:
            parts = meta.split()
            if len(parts) >= 3:
                blobs[path] = parts[2]
    return blobs


def git_show(ref, path):
    try:
        return git("show", f"{ref}:{path}")
    except subprocess.CalledProcessError:
        return None


def fuzz_mode(event, request):
    if event == "schedule" and request == LONG_FUZZ:
        return "long"
    if event == "workflow_dispatch":
        return "extended"
    return "pr"


def compute_check_keys(entries, workflow_text, *, mode="pr"):
    """Compute a deterministic content key for every check from tree entries and workflow YAML."""
    preamble, jobs, _ = parse_workflow(workflow_text)
    path_entries = [(entry, entry.split("\t", 1)[1]) for entry in entries]
    all_paths = [path for _, path in path_entries]
    app_block = jobs.get("app", "")
    shard_block = jobs.get("sync-models-shard", "")

    keys = {}
    for check, patterns in CHECKS.items():
        hasher = hashlib.sha256()
        hasher.update(f"v1\0{check}\0".encode())
        if check == "choice-of-checks":
            hasher.update("\0".join(all_paths).encode())
            hasher.update(b"\0--content--\0")
            matched = [
                entry for entry, path in path_entries
                if any(matches(pattern, path) for pattern in CHOICE_CONTENT_INPUTS)
            ]
            hasher.update("\0".join(matched).encode())
        else:
            hasher.update("\0".join(patterns).encode())
            hasher.update(b"\0--files--\0")
            matched = [entry for entry, path in path_entries if is_direct_input(check, path)]
            hasher.update("\0".join(matched).encode())
        hasher.update(b"\0--workflow--\0")
        hasher.update(preamble.encode())
        hasher.update(b"\0")
        hasher.update(jobs.get(check, "").encode())
        if check in NEED_APP:
            hasher.update(b"\0--app-job--\0")
            hasher.update(app_block.encode())
        if check == "sync-models":
            hasher.update(b"\0--shard-job--\0")
            hasher.update(shard_block.encode())
            hasher.update(json.dumps(build_sync_model_shards(entries), sort_keys=True).encode())
        if check in ("swift-fuzz", "deckclip-fuzz"):
            hasher.update(f"\0--fuzz-mode--\0{mode}".encode())
        keys[check] = hasher.hexdigest()
    return keys


# Only narrow a PR for known leaf inputs. Shared code, changes to the harness and
# new areas keep the entire job. A push, scheduled run or release always uses full keys.
SCENARIOS = {
    "storage-and-settings": {"storage", "history-strip", "pasteboard-fallback", "panel", "settings"},
    "chat-and-sync": {"ai-chat", "cloud-sync", "remote-ai"},
    "deckclip-with-app": {"deckclip"},
    "unit-tests": {"unit", "orbit"},
    "ai-providers": {"providers", "agents"},
}

APP_SCENARIOS = {
    # HorizontalHistoryCardView lays out the restored source icon using HistoryStripView.margin.
    "Deck/Features/Panel/History/HistoryStripView": {"history-strip", "panel", "cloud-sync"},
    "Deck/Features/Panel/History/": {"history-strip", "panel"},
    # Cloud sync renders a restored source icon and the pasteboard check uses the native drag helper.
    "Deck/Features/Panel/Cards/": {"history-strip", "panel", "cloud-sync", "pasteboard-fallback"},
    "Deck/Core/Panel/HistoryWheelDelta.swift": {"history-strip", "panel"},
    "Deck/Features/AI/Chat/Transcript/": {"ai-chat"},
    "Deck/Features/AI/Chat/History/": {"ai-chat"},
    "Deck/Features/Settings/Pages/StorageSettingsView": {"panel", "settings"},
    "Deck/Features/Settings/Pages/": {"settings"},
    "Deck/App/Checks/SettingsWindowCheck": {"settings"},
    "Deck/App/Checks/HistoryStripCheck": {"history-strip"},
    "Deck/App/Checks/PanelCheck": {"panel"},
    "Deck/App/Checks/AIChatStage": {"ai-chat"},
    "Deck/App/Checks/CloudSyncCheck": {"cloud-sync"},
    "Deck/App/Checks/RemoteAICheck": {"remote-ai"},
    "Deck/App/Checks/DeckClipHost": {"deckclip", "ai-chat"},
    "Deck/App/Checks/MemOptBenchmark+PasteboardFallback": {"pasteboard-fallback"},
    "DeckTests/Integration/CLI/": {"deckclip"},
    "deckclip/": {"deckclip"},
}


def affected_scenarios(check, path):
    if check in NEED_APP:
        for prefix, scenarios in APP_SCENARIOS.items():
            if path.startswith(prefix):
                return SCENARIOS[check] & scenarios
    elif check == "unit-tests":
        if path.startswith(("DeckTests/Integration/Orbit/", "Deck/Features/Orbit/OrbitCLIBridgeService.swift")):
            return {"orbit"}
        if not path.startswith("Deck/Core/Orbit/"):
            return {"unit"}
    elif check == "ai-providers":
        if path.startswith(("Deck/Core/AI/Agents/", "Deck/Features/AI/Agents/", "DeckTests/Integration/Agents/")):
            return {"agents"}
        if path.startswith("Deck/Features/AI/Providers/"):
            return {"providers"}
    return SCENARIOS[check]


def affected_models(paths):
    """Run all configurations of each independent model. Fall back on shared inputs or deletions."""
    folder = ROOT / "DeckSync/Spec"
    models = set()
    changed_modules = set()
    for path in paths:
        if not is_direct_input("sync-models", path):
            continue
        source = ROOT / path
        if source.parent != folder or source.suffix not in (".cfg", ".tla") or not source.is_file():
            return set()
        if source.suffix == ".tla":
            changed_modules.add(source.stem)
            models.add(source.stem)
        else:
            models.add(source.stem.split("-", 1)[0])
    configured = {cfg.stem.split("-", 1)[0] for cfg in folder.glob("*.cfg")}
    if not models or not models <= configured:
        return set()
    # Any reference from another module (including EXTENDS and INSTANCE) may
    # change its behavior. False positives in comments only expand coverage.
    for source in folder.glob("*.tla"):
        if source.stem not in models and changed_modules.intersection(re.findall(r"\w+", source.read_text())):
            return set()
    return models


def scope_pr(reasons, keys, paths):
    """Narrow individual jobs and isolate partial passes from full and differently scoped runs."""
    scopes = {}
    if any(p in MACHINERY for p in paths):
        return scopes
    if "sync-models" in reasons and (models := affected_models(paths)):
        scopes["sync-models"] = sorted(models)
    for check, full in SCENARIOS.items():
        if check not in reasons:
            continue
        inputs = [p for p in paths if is_direct_input(check, p)]
        selected = set().union(*(affected_scenarios(check, path) for path in inputs))
        if not inputs:
            continue
        if not selected:
            del reasons[check]
        elif selected != full:
            scopes[check] = sorted(selected)
    for check, scope in scopes.items():
        keys[check] = hashlib.sha256("\0".join([keys[check], *scope]).encode()).hexdigest()
    return scopes


def build_sync_model_shards(entries, models=None):
    """Keep long TLC configurations off each other's critical paths. Include every negative control."""
    buckets = {}
    for entry in sorted(entries):
        path = entry.split("\t", 1)[1]
        if not path.startswith("DeckSync/Spec/") or not path.endswith(".cfg"):
            continue
        cfg = Path(path).name
        module = Path(cfg).stem.split("-", 1)[0]
        if models is not None and module not in models:
            continue
        if cfg in {
            "PersonalSync-two.cfg", "PersonalSync-three.cfg",
            "Relay-two.cfg", "Relay-one.cfg", "Direct-restores.cfg",
            "Switch-forgery.cfg", "Switch-forgery-keys.cfg", "Replica-nearby.cfg", "Vault-three.cfg",
        }:
            name = Path(cfg).stem
        elif module in {"PersonalSync", "Switch", "Replica", "Direct", "Relay"}:
            name = module
        else:
            name = "Other"
        buckets.setdefault(name, []).append(cfg)
    return [{"name": name, "configs": " ".join(items)} for name, items in buckets.items()]


def resolve_base(event, base):
    """Resolve the git ref to compare HEAD against, or None if unavailable."""
    if event == "pull_request":
        if len(git("rev-list", "--parents", "--max-count=1", "HEAD").split()) != 3:
            return None
        return "HEAD^1"
    if not base.strip("0"):
        return None
    try:
        git("fetch", "--no-tags", "--depth=1", "--filter=blob:none", "origin", base)
    except subprocess.CalledProcessError:
        return None
    return base


def changed_paths(event, base):
    """The paths that differ from the commit the change is compared with, or None without such a commit."""
    resolved = resolve_base(event, base)
    if resolved is None:
        return None
    return git("diff", "--name-only", "--no-renames", "-z", resolved, "HEAD").split("\0")[:-1]


def refine_machinery_only(selected, paths, head_keys, base_ref, *, mode="pr"):
    """Drop checks selected solely via ci.yml edits when their own content key is unchanged vs base.

    When any Python file in MACHINERY_SCRIPTS changed (e.g. `checks.py` narrowed a check's patterns),
    skip refinement here because `base_keys` would otherwise be computed with HEAD's `CHECKS` dict;
    `history.resolve_history` still safely reuses checks whose hashed patterns + files match history.
    """
    if not base_ref or not selected:
        return selected
    if any(path in MACHINERY_SCRIPTS for path in paths):
        return selected
    base_workflow = git_show(base_ref, WORKFLOW_PATH)
    if base_workflow is None:
        return selected
    try:
        base_entries = ls_tree(base_ref)
    except subprocess.CalledProcessError:
        return selected
    base_keys = compute_check_keys(base_entries, base_workflow, mode=mode)

    refined = {}
    for check, found in selected.items():
        if check in NON_REUSABLE:
            refined[check] = found
            continue
        if check == "choice-of-checks":
            if head_keys.get(check) != base_keys.get(check):
                refined[check] = found
            continue
        direct = [path for path in paths if is_direct_input(check, path)]
        if direct:
            refined[check] = direct
        elif head_keys.get(check) != base_keys.get(check):
            refined[check] = found
    if refined.keys() & NEED_APP and "app" not in refined:
        refined["app"] = [path for check in NEED_APP for path in refined.get(check, ())]
    return refined


def choose(event, base, request, *, head_keys=None):
    """The checks to run, each with the reason, and what they were chosen by."""
    if event == "schedule" and request == LONG_FUZZ:
        return dict.fromkeys(("swift-fuzz", "deckclip-fuzz"), "requested"), "The long fuzz run.", None
    if event in ("schedule", "workflow_dispatch"):
        wanted = {request} if request in CHECKS else CHECKS.keys() - {NEEDS_CHANGE}
        wanted |= {"app"} if wanted & NEED_APP else set()
        return dict.fromkeys(sorted(wanted), "requested"), "Requested by hand or by the schedule.", None

    base_ref = resolve_base(event, base)
    if base_ref is None:
        return dict.fromkeys(CHECKS, "nothing to compare with"), "There is no earlier commit to compare with.", None

    paths = git("diff", "--name-only", "--no-renames", "-z", base_ref, "HEAD").split("\0")[:-1]
    selected = select(paths)
    if head_keys is not None:
        mode = fuzz_mode(event, request)
        selected = refine_machinery_only(selected, paths, head_keys, base_ref, mode=mode)

    reasons = {
        check: f"`{found[0]}`" + (f" and {len(found) - 1} more" if len(found) > 1 else "")
        for check, found in selected.items()
    }
    return reasons, f"{len(paths)} changed files.", paths


def app_key(entries=None, workflow_text=None):
    """Stands for the content of everything the app is built from and for how ci.yml builds it."""
    entries = ls_tree("HEAD") if entries is None else entries
    workflow_text = (ROOT / WORKFLOW_PATH).read_text(encoding="utf-8") if workflow_text is None else workflow_text
    return compute_check_keys(entries, workflow_text)["app"]


def _int_env(name):
    value = os.environ.get(name, "").strip()
    return int(value) if value.isdigit() else 0


def _pr_env():
    value = os.environ.get("PR_NUMBER", "").strip()
    return int(value) if value.isdigit() else None


def main():
    event = os.environ.get("EVENT", "")
    base = os.environ.get("BASE", "")
    request = os.environ.get("REQUEST", "")
    mode = fuzz_mode(event, request)

    entries = ls_tree("HEAD")
    workflow_text = (ROOT / WORKFLOW_PATH).read_text(encoding="utf-8")
    tree_id = git("rev-parse", "HEAD^{tree}").strip()
    head_sha = git("rev-parse", "HEAD").strip()
    keys = compute_check_keys(entries, workflow_text, mode=mode)
    _, _, job_names = parse_workflow(workflow_text)

    reasons, chosen_by, paths = choose(event, base, request, head_keys=keys)

    scopes = scope_pr(reasons, keys, paths) if event == "pull_request" and paths else {}
    reused = {}
    adopted = {}
    run_now = list(reasons)
    app_run_id = ""
    await_app = {}
    cancel_runs = []

    if event in ("pull_request", "push", "merge_group"):
        ctx = history.RunContext(
            repo=os.environ.get("GITHUB_REPOSITORY", ""),
            workflow_file="ci.yml",
            artifact_name=PLAN_ARTIFACT,
            event=event,
            run_id=_int_env("GITHUB_RUN_ID"),
            run_number=_int_env("GITHUB_RUN_NUMBER"),
            head_repo=(
                os.environ.get("HEAD_REPO", "")
                if event == "pull_request"
                else os.environ.get("GITHUB_REPOSITORY", "")
            ),
            head_ref=os.environ.get("HEAD_REF", ""),
            pr_number=_pr_env(),
            token=os.environ.get("GH_TOKEN", ""),
        )
        client = history.GitHubClient(ctx.repo, ctx.token)
        resolution = history.resolve_history(
            reasons,
            keys,
            job_names,
            tree_id=tree_id,
            ctx=ctx,
            client=client,
            planner_job_name=job_names.get("changes", "Choose the checks"),
            non_reusable=NON_REUSABLE,
            need_app=NEED_APP,
            macos_checks=MACOS_CHECKS,
            trusted_ci_blobs=tree_blobs_for(entries, MACHINERY),
        )
        reused = resolution["reused"]
        adopted = resolution["adopted"]
        run_now = resolution["run"]
        app_run_id = resolution["app_run_id"]
        await_app = resolution["await_app"]
        cancel_runs = resolution["cancel_runs"]

    sync_shards = build_sync_model_shards(entries, scopes.get("sync-models")) if "sync-models" in run_now else []

    plan_path = os.environ.get("PLAN_PATH", "")
    if plan_path:
        plan = {
            "version": 1,
            "head_sha": head_sha,
            "tree_id": tree_id,
            "event": event,
            "needed": list(reasons),
            "scopes": scopes,
            "run": run_now,
            "reused": {k: v["run_id"] for k, v in reused.items()},
            "adopted": {k: v["run_id"] for k, v in adopted.items()},
            "keys": keys,
        }
        Path(plan_path).parent.mkdir(parents=True, exist_ok=True)
        Path(plan_path).write_text(json.dumps(plan, sort_keys=True), encoding="utf-8")

    table = []
    for check in CHECKS:
        if check in run_now:
            status = f"Run ({reasons[check]})"
            if check in scopes:
                status += " — " + ", ".join(scopes[check])
        elif check in reused:
            info = reused[check]
            label = "tree match" if info.get("source") == "tree" else "content key match"
            status = f"Reused ([run {info['run_id']}]({info['url']}), {label})"
        elif check in adopted:
            info = adopted[check]
            status = f"Adopted in-flight ([run {info['run_id']}]({info['url']}))"
        else:
            status = ""
        table.append(f"| {check} | {status} |")

    headline = (
        f"{chosen_by} {len(reasons)} needed: "
        f"{len(run_now)} run, {len(reused)} reused, {len(adopted)} adopted in-flight."
    )
    summary = [headline]
    if cancel_runs:
        summary.append(f"Scheduled cancellation of obsolete PR run(s): {', '.join(map(str, cancel_runs))}.")
    summary.extend(["", "| Check | Decision |", "| --- | --- |", *table])
    print("\n".join(summary))

    outputs = {
        "checks": json.dumps(list(reasons)),
        "scenarios": json.dumps(sorted(s for c, full in SCENARIOS.items() if c in reasons for s in scopes.get(c, full))),
        "run": json.dumps(run_now),
        "reused": json.dumps(reused),
        "adopted": json.dumps(adopted),
        "inputs": json.dumps({check: "\n".join(map(sparse, patterns)) for check, patterns in CHECKS.items()}),
        "app-key": keys["app"],
        "unit-key": keys["unit-tests"],
        "app-run-id": app_run_id,
        "await-app": json.dumps(await_app),
        "sync-model-shards": json.dumps(sync_shards),
        "cancel-runs": json.dumps(cancel_runs),
    }
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as file:
        file.writelines(f"{name}={value}\n" for name, value in outputs.items())
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as file:
        file.write("\n".join(summary) + "\n")


if __name__ == "__main__":
    main()
