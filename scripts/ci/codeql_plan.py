#!/usr/bin/env python3
"""Choose which CodeQL languages to analyze for a change, reusing verified SARIF results on PRs.

- On schedule / workflow_dispatch: analyze all languages fresh.
- On push to main: analyze only languages whose inputs changed since `base`, so non-Swift commits
  do not spend 26 minutes running `Analyze swift` on macOS while keeping Code Scanning fresh on main.
- On pull_request / merge_group: analyze only changed languages that have not already succeeded (and
  are not already running in-flight on the same PR) with the exact same content key. When a language
  is reused on a PR, emit `reupload` so a 5-second Linux job re-uploads the cached filtered SARIF to
  the PR head commit, preserving full GitHub Code Scanning PR diffing without re-running macOS builds.
"""

import hashlib
import json
import os
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
import checks  # noqa: E402
import history  # noqa: E402
from app_inputs import APP  # noqa: E402

WORKFLOW_PATH = ".github/workflows/codeql.yml"
PLAN_ARTIFACT = "codeql-plan"

APP_INPUTS_PATH = "scripts/ci/app_inputs.py"

LANGUAGES = {
    "actions": {
        "inputs": [".github/workflows/", ".github/actions/"],
        "runner": "ubuntu-latest",
        "build_mode": "none",
        "timeout": 20,
    },
    "c-cpp": {
        "inputs": [
            "**/*.c", "**/*.cc", "**/*.cpp", "**/*.cxx",
            "**/*.h", "**/*.hpp", "**/*.m", "**/*.mm", "**/*.inc",
            "Deck/ThirdParty/",
        ],
        "runner": "ubuntu-latest",
        "build_mode": "none",
        "timeout": 20,
    },
    "javascript-typescript": {
        "inputs": [
            "**/*.js", "**/*.jsx", "**/*.mjs", "**/*.cjs",
            "**/*.ts", "**/*.tsx", "**/*.mts", "**/*.cts",
        ],
        "runner": "ubuntu-latest",
        "build_mode": "none",
        "timeout": 20,
    },
    "python": {
        "inputs": ["**/*.py"],
        "runner": "ubuntu-latest",
        "build_mode": "none",
        "timeout": 20,
    },
    "rust": {
        "inputs": ["deckclip/"],
        "runner": "ubuntu-latest",
        "build_mode": "none",
        "timeout": 20,
    },
    "swift": {
        "inputs": [*APP, APP_INPUTS_PATH],
        "runner": "macos-26-intel",
        "build_mode": "manual",
        "timeout": 60,
    },
}

MACHINERY = [WORKFLOW_PATH, "scripts/ci/codeql_results.py", "scripts/ci/codeql_plan.py"]
# The general CI planner supplies Git and matching helpers.
# Hash the effective patterns and matched files below. Still verify the planner
# itself before trusting a different PR.
TRUSTED_SCRIPTS = [*MACHINERY, APP_INPUTS_PATH, "scripts/ci/checks.py", "scripts/ci/history.py"]
JOB_NAMES = {language: f"Analyze {language}" for language in LANGUAGES}
SARIF_ARTIFACTS = {language: f"codeql-sarif-{language}" for language in LANGUAGES}


def is_language_input(language, path):
    # These bundled resources are never passed to the Swift compiler. Keep asset
    # and string catalogs in the key because Xcode can generate Swift symbols.
    if (language == "swift" and path.startswith("Deck/Resources/")
            and ".xcassets/" not in path and ".icon/" not in path
            and path.endswith((".aiff", ".ink", ".js", ".md", ".png", ".svg", ".webp"))):
        return False
    return any(checks.matches(pattern, path) for pattern in LANGUAGES[language]["inputs"] + MACHINERY)


def select_languages(paths):
    """The languages whose inputs are touched by `paths`."""
    selected = {}
    for language in LANGUAGES:
        found = [path for path in paths if is_language_input(language, path)]
        if found:
            selected[language] = found
    return selected


def compute_language_keys(entries, workflow_text):
    """Deterministic content key per CodeQL language."""
    path_entries = [(entry, entry.split("\t", 1)[1]) for entry in entries]
    keys = {}
    for language, spec in LANGUAGES.items():
        hasher = hashlib.sha256()
        hasher.update(f"codeql-v1\0{language}\0".encode())
        hasher.update("\0".join(spec["inputs"]).encode())
        hasher.update(b"\0--files--\0")
        matched = [
            entry for entry, path in path_entries
            if is_language_input(language, path)
        ]
        hasher.update("\0".join(matched).encode())
        hasher.update(b"\0--workflow--\0")
        hasher.update(workflow_text.encode())
        keys[language] = hasher.hexdigest()
    return keys


def choose_languages(event, base):
    """Select languages needed for the event, returning `(reasons, chosen_by)`."""
    if event in ("schedule", "workflow_dispatch"):
        return dict.fromkeys(LANGUAGES, "requested"), "Requested by hand or by the schedule."
    paths = checks.changed_paths(event, base)
    if paths is None:
        return dict.fromkeys(LANGUAGES, "nothing to compare with"), "There is no earlier commit to compare with."
    reasons = {
        lang: f"`{found[0]}`" + (f" and {len(found) - 1} more" if len(found) > 1 else "")
        for lang, found in select_languages(paths).items()
    }
    return reasons, f"{len(paths)} changed files."


def matrix_entries(languages):
    return [
        {
            "language": lang,
            "runner": LANGUAGES[lang]["runner"],
            "build-mode": LANGUAGES[lang]["build_mode"],
            "timeout": LANGUAGES[lang]["timeout"],
        }
        for lang in languages
    ]


def reupload_entries(reused):
    return [
        {
            "language": lang,
            "run-id": str(info["run_id"]),
            "artifact": SARIF_ARTIFACTS[lang],
        }
        for lang, info in reused.items()
    ]


def adopted_entries(adopted):
    return [
        {
            "language": lang,
            "run-id": str(info["run_id"]),
            "job-name": info["job_name"],
            "url": info.get("url", ""),
            "artifact": SARIF_ARTIFACTS[lang],
        }
        for lang, info in adopted.items()
    ]


def main():
    event = os.environ.get("EVENT", "")
    base = os.environ.get("BASE", "")

    entries = checks.ls_tree("HEAD")
    workflow_text = (checks.ROOT / WORKFLOW_PATH).read_text(encoding="utf-8")
    tree_id = checks.git("rev-parse", "HEAD^{tree}").strip()
    head_sha = checks.git("rev-parse", "HEAD").strip()
    keys = compute_language_keys(entries, workflow_text)

    reasons, chosen_by = choose_languages(event, base)
    reused = {}
    adopted = {}
    run_now = list(reasons)
    cancel_runs = []

    # On pull_request / merge_group, reuse verified passes (with live SARIF artifact for re-upload)
    # and adopt in-flight runs; on push to main, always analyze changed languages fresh.
    if event in ("pull_request", "merge_group"):
        ctx = history.RunContext(
            repo=os.environ.get("GITHUB_REPOSITORY", ""),
            workflow_file="codeql.yml",
            artifact_name=PLAN_ARTIFACT,
            event=event,
            run_id=checks._int_env("GITHUB_RUN_ID"),
            run_number=checks._int_env("GITHUB_RUN_NUMBER"),
            head_repo=(
                os.environ.get("HEAD_REPO", "")
                if event == "pull_request"
                else os.environ.get("GITHUB_REPOSITORY", "")
            ),
            head_ref=os.environ.get("HEAD_REF", ""),
            pr_number=checks._pr_env(),
            token=os.environ.get("GH_TOKEN", ""),
        )
        client = history.GitHubClient(ctx.repo, ctx.token)
        resolution = history.resolve_history(
            reasons,
            keys,
            JOB_NAMES,
            tree_id=tree_id,
            ctx=ctx,
            client=client,
            planner_job_name="Choose CodeQL languages",
            macos_checks=frozenset({"swift"}),
            trusted_ci_blobs=checks.tree_blobs_for(entries, TRUSTED_SCRIPTS),
            required_reuse_artifacts=SARIF_ARTIFACTS,
        )
        reused = resolution["reused"]
        adopted = resolution["adopted"]
        run_now = resolution["run"]
        cancel_runs = resolution["cancel_runs"]

    plan_path = os.environ.get("PLAN_PATH", "")
    if plan_path:
        plan = {
            "version": 1,
            "head_sha": head_sha,
            "tree_id": tree_id,
            "event": event,
            "needed": list(reasons),
            "run": run_now,
            "reused": {k: v["run_id"] for k, v in reused.items()},
            "adopted": {k: v["run_id"] for k, v in adopted.items()},
            "keys": keys,
        }
        Path(plan_path).parent.mkdir(parents=True, exist_ok=True)
        Path(plan_path).write_text(json.dumps(plan, sort_keys=True), encoding="utf-8")

    rows = []
    for lang in LANGUAGES:
        if lang in run_now:
            status = f"Run ({reasons[lang]})"
        elif lang in reused:
            info = reused[lang]
            status = f"Reused SARIF ([run {info['run_id']}]({info['url']}))"
        elif lang in adopted:
            info = adopted[lang]
            status = f"Adopted in-flight ([run {info['run_id']}]({info['url']}))"
        else:
            status = ""
        rows.append(f"| {lang} | {status} |")

    headline = (
        f"{chosen_by} {len(reasons)} CodeQL language(s) needed: "
        f"{len(run_now)} run, {len(reused)} reused, {len(adopted)} adopted in-flight."
    )
    summary = [headline]
    if cancel_runs:
        summary.append(f"Scheduled cancellation of obsolete PR CodeQL run(s): {', '.join(map(str, cancel_runs))}.")
    summary.extend(["", "| Language | Decision |", "| --- | --- |", *rows])
    print("\n".join(summary))

    outputs = {
        "matrix": json.dumps(matrix_entries(run_now)),
        "reupload": json.dumps(reupload_entries(reused)),
        "adopted-list": json.dumps(adopted_entries(adopted)),
        "run": json.dumps(run_now),
        "reused": json.dumps(reused),
        "adopted": json.dumps(adopted),
        "cancel-runs": json.dumps(cancel_runs),
    }
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as file:
        file.writelines(f"{name}={value}\n" for name, value in outputs.items())
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as file:
        file.write("\n".join(summary) + "\n")


if __name__ == "__main__":
    main()
