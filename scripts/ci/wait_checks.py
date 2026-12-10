#!/usr/bin/env python3
"""Wait for adopted in-flight CI jobs and verify final check results (including release verification).

Modes:
  --await-app       Wait until an adopted in-flight `App build` job succeeds so downstream jobs can use its app.
  --wait-adopted    Wait until adopted in-flight jobs finish (used by CodeQL).
  --verify-results  Verify every locally run check succeeded and every adopted in-flight check finishes green.
  --verify-release  Verify every required release check passed on `main` via content key or verified check-runs.
"""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
import checks  # noqa: E402
import history  # noqa: E402


def poll_adopted_jobs(adopted, client, *, poll_seconds=15, timeout_seconds=3900, sleep_fn=time.sleep, clock=time.monotonic):
    """Wait until every adopted job completes; return `(satisfied, problems)`."""
    pending = dict(adopted)
    satisfied = {}
    problems = []
    deadline = clock() + timeout_seconds

    while pending:
        by_run = {}
        for check, info in pending.items():
            by_run.setdefault(info["run_id"], []).append((check, info))

        for run_id, items in by_run.items():
            try:
                jobs = client.list_run_jobs(run_id, use_cache=False)
                jobs_by_name = history._job_map(jobs)
            except Exception as error:
                print(f"::warning::Failed to poll jobs of run {run_id}: {error}")
                continue

            missing = []
            for check, info in items:
                job = jobs_by_name.get(info["job_name"])
                if job is None:
                    missing.append((check, info))
                    continue
                if job.get("status") != "completed":
                    continue
                url = job.get("html_url") or info.get("url", "")
                conclusion = job.get("conclusion") or "unknown"
                if conclusion == "success":
                    satisfied[check] = {"run_id": run_id, "job_name": info["job_name"], "url": url}
                else:
                    problems.append(
                        f"{check}: adopted job '{info['job_name']}' in run {run_id} finished with {conclusion} ({url})"
                    )
                pending.pop(check, None)

            if missing:
                try:
                    run_info = client.get_workflow_run(run_id)
                except Exception:
                    run_info = {}
                if run_info.get("status") == "completed":
                    run_url = run_info.get("html_url", "")
                    conclusion = run_info.get("conclusion") or "completed"
                    for check, info in missing:
                        problems.append(
                            f"{check}: adopted run {run_id} ended ({conclusion}) without completing "
                            f"'{info['job_name']}' ({run_url})"
                        )
                        pending.pop(check, None)

        if not pending:
            break
        if clock() >= deadline:
            for check, info in pending.items():
                problems.append(
                    f"{check}: timed out waiting for adopted job '{info['job_name']}' in run {info['run_id']}"
                )
            break
        print(f"Waiting for {len(pending)} adopted job(s): {', '.join(sorted(pending))}")
        sleep_fn(poll_seconds)

    return satisfied, problems


def run_await_app(client, await_app_raw, *, poll_seconds=10, timeout_seconds=2400):
    info = json.loads(await_app_raw or "{}")
    if not info:
        return 0
    satisfied, problems = poll_adopted_jobs(
        {"app": info},
        client,
        poll_seconds=poll_seconds,
        timeout_seconds=timeout_seconds,
    )
    if problems:
        for problem in problems:
            print(f"::error::{problem}")
        return 1
    print(f"Adopted App build succeeded: {satisfied['app']['url']}")
    return 0


def verify_results(results, run_list, reused, adopted, client, *, poll_seconds=15, timeout_seconds=3900):
    """Compare local job results with the plan and wait for any adopted in-flight jobs."""
    problems = []
    run_set = set(run_list)

    for key, value in results.items():
        actual = value.get("result")
        if key == "changes":
            if actual != "success":
                problems.append(f"changes: {actual} instead of success")
        elif key == "await-app":
            if actual not in ("success", "skipped"):
                problems.append(f"await-app: {actual} instead of success or skipped")
        elif key in checks.CHECKS:
            expected = "success" if key in run_set else "skipped"
            if actual != expected:
                problems.append(f"{key}: {actual} instead of {expected}")

    satisfied_adopted = {}
    if adopted:
        if client is None:
            for check, info in adopted.items():
                problems.append(f"{check}: cannot poll adopted run {info['run_id']} without GitHub credentials")
        else:
            satisfied_adopted, adopted_problems = poll_adopted_jobs(
                adopted,
                client,
                poll_seconds=poll_seconds,
                timeout_seconds=timeout_seconds,
            )
            problems.extend(adopted_problems)

    summary_lines = ["### CI check summary", "", "| Check | Outcome |", "| --- | --- |"]
    for check in checks.CHECKS:
        if check in run_set:
            outcome = (results.get(check) or {}).get("result", "missing")
            summary_lines.append(f"| {check} | {outcome} |")
        elif check in reused:
            info = reused[check]
            summary_lines.append(f"| {check} | reused ([run {info['run_id']}]({info['url']})) |")
        elif check in satisfied_adopted:
            info = satisfied_adopted[check]
            summary_lines.append(f"| {check} | adopted pass ([run {info['run_id']}]({info['url']})) |")
        elif check in adopted:
            info = adopted[check]
            summary_lines.append(f"| {check} | adopted failed ([run {info['run_id']}]({info['url']})) |")
    summary = "\n".join(summary_lines) + "\n"
    return problems, summary


RUN_URL_RE = re.compile(r"/actions/runs/(\d+)(?:/|$)")


def _latest_main_actions_conclusion(check_runs, client, main_ctx, *, workflow_cache):
    """Return the latest non-skipped GitHub Actions check-run conclusion that ran on protected `main`."""
    actions_runs = [
        run for run in check_runs
        if isinstance(run.get("app"), dict) and run["app"].get("slug") == "github-actions"
    ]
    actions_runs.sort(key=lambda run: run.get("id", 0), reverse=True)
    for run in actions_runs:
        state = run.get("conclusion") or run.get("status")
        if not state or state == "skipped":
            continue
        details_url = run.get("details_url") or ""
        match = RUN_URL_RE.search(details_url)
        if not match:
            continue
        run_id = int(match.group(1))
        if run_id not in workflow_cache:
            try:
                workflow_cache[run_id] = client.get_workflow_run(run_id)
            except Exception:
                workflow_cache[run_id] = {}
        if history.is_main_branch_run(workflow_cache[run_id], main_ctx):
            return state
    return ""


def _ancestor_matches_key(commit, check_id, head_key):
    """Confirm an ancestor commit has the exact same content key as HEAD for `check_id`."""
    try:
        ancestor_workflow = checks.git_show(commit, checks.WORKFLOW_PATH)
        if ancestor_workflow is None:
            checks.git("fetch", "--no-tags", "--depth=1", "--filter=blob:none", "origin", commit)
            ancestor_workflow = checks.git_show(commit, checks.WORKFLOW_PATH)
        if ancestor_workflow is None:
            return False
        ancestor_entries = checks.ls_tree(commit)
        ancestor_keys = checks.compute_check_keys(ancestor_entries, ancestor_workflow, mode="pr")
        return ancestor_keys.get(check_id) == head_key
    except subprocess.CalledProcessError:
        return False


def verify_release_checks(
    check_names,
    *,
    repo,
    sha,
    token,
    client=None,
    entries=None,
    workflow_text=None,
    ancestor_key_matcher=_ancestor_matches_key,
):
    """Verify every required release check passed on `main` for HEAD's exact inputs."""
    client = client or history.GitHubClient(repo, token)
    entries = checks.ls_tree("HEAD") if entries is None else entries
    workflow_text = (checks.ROOT / checks.WORKFLOW_PATH).read_text(encoding="utf-8") if workflow_text is None else workflow_text
    keys = checks.compute_check_keys(entries, workflow_text, mode="pr")
    _, _, job_names = checks.parse_workflow(workflow_text)
    name_to_check = {job_name: check for check, job_name in job_names.items() if check in checks.CHECKS}

    ci_checks = [name_to_check[name] for name in check_names if name in name_to_check]
    verified_by_key = history.find_verified_passes(
        ci_checks,
        keys,
        job_names,
        repo=repo,
        workflow_file="ci.yml",
        artifact_name=checks.PLAN_ARTIFACT,
        token=token,
        trusted_ci_blobs=checks.tree_blobs_for(entries, checks.MACHINERY),
        client=client,
    ) if ci_checks else {}

    main_ctx = history.RunContext(
        repo=repo,
        workflow_file="ci.yml",
        artifact_name=checks.PLAN_ARTIFACT,
        event="push",
        run_id=0,
        run_number=0,
        head_repo=repo,
        token=token,
    )
    workflow_cache = {}
    commits = None
    failures = []
    for name in check_names:
        check_id = name_to_check.get(name)
        if check_id and check_id in verified_by_key:
            info = verified_by_key[check_id]
            print(f"{name} verified by content key in run {info['run_id']} ({info['url']})")
            continue

        # Non-CI checks (e.g. Git hygiene) must pass directly on HEAD on `main`.
        if check_id is None:
            result = _latest_main_actions_conclusion(
                client.list_commit_check_runs(sha, name), client, main_ctx, workflow_cache=workflow_cache,
            )
            if result != "success":
                failures.append(f"{name}: {result or 'did not pass on HEAD'} ({sha})")
            else:
                print(f"{name} passed on {sha}")
            continue

        if commits is None:
            commits = client.list_commits(sha, per_page=60)

        result = ""
        found_commit = ""
        for commit in commits:
            state = _latest_main_actions_conclusion(
                client.list_commit_check_runs(commit, name), client, main_ctx, workflow_cache=workflow_cache,
            )
            if state:
                result = state
                found_commit = commit
                break

        if result != "success":
            failures.append(f"{name}: {result or 'did not run on the last 60 commits'}")
        elif found_commit != sha and not ancestor_key_matcher(found_commit, check_id, keys[check_id]):
            failures.append(f"{name}: last pass on {found_commit} does not match HEAD content key")
        else:
            print(f"{name} passed on {found_commit}")

    return failures


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--await-app", action="store_true")
    group.add_argument("--wait-adopted", action="store_true")
    group.add_argument("--verify-results", action="store_true")
    group.add_argument("--verify-release", nargs="+", metavar="CHECK_NAME")
    args = parser.parse_args(argv)

    repo = os.environ.get("GITHUB_REPOSITORY", "")
    token = os.environ.get("GH_TOKEN", "")
    client = history.GitHubClient(repo, token) if (repo and token) else None

    if args.await_app:
        if client is None:
            print("::error::Missing GITHUB_REPOSITORY or GH_TOKEN to await adopted App build")
            return 1
        return run_await_app(client, os.environ.get("AWAIT_APP", ""))

    if args.wait_adopted:
        adopted = json.loads(os.environ.get("ADOPTED_CHECKS", "{}") or "{}")
        if not adopted:
            return 0
        if client is None:
            print("::error::Missing GITHUB_REPOSITORY or GH_TOKEN to wait for adopted jobs")
            return 1
        _, problems = poll_adopted_jobs(adopted, client)
        for problem in problems:
            print(f"::error::{problem}")
        return 1 if problems else 0

    if args.verify_results:
        results = json.loads(os.environ.get("RESULTS", "{}"))
        run_list = json.loads(os.environ.get("RUN_CHECKS", "[]") or "[]")
        reused = json.loads(os.environ.get("REUSED_CHECKS", "{}") or "{}")
        adopted = json.loads(os.environ.get("ADOPTED_CHECKS", "{}") or "{}")
        problems, summary = verify_results(results, run_list, reused, adopted, client)
        summary_path = os.environ.get("GITHUB_STEP_SUMMARY", "")
        if summary_path:
            with open(summary_path, "a", encoding="utf-8") as file:
                file.write(summary)
        for problem in problems:
            print(f"::error::{problem}")
        return 1 if problems else 0

    if args.verify_release:
        sha = os.environ.get("GITHUB_SHA", "")
        failures = verify_release_checks(args.verify_release, repo=repo, sha=sha, token=token, client=client)
        for failure in failures:
            print(f"::error::{failure}")
        return 1 if failures else 0

    return 0


if __name__ == "__main__":
    sys.exit(main())
