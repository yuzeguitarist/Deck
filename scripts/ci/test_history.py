"""Tests for content-addressed CI reuse, security isolation, in-flight adoption, cancellation, and waiters:
python3 -m unittest discover -s scripts/ci
"""

import io
import json
from pathlib import Path
import sys
import unittest
from unittest import mock
import urllib.error
import urllib.request
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))

import checks  # noqa: E402
import history  # noqa: E402
import wait_checks  # noqa: E402

JOB_NAMES = {
    "changes": "Choose the checks",
    "app": "App build",
    "storage-and-settings": "Storage, search and settings",
    "chat-and-sync": "Chat window and sync",
    "deckclip-with-app": "deckclip with the app",
    "unit-tests": "Swift unit tests",
    "sync-models": "TLA+ models of sync",
    "rust-tests": "Rust tests",
    "dependency-review": "Dependency review",
}
MACOS_CHECKS = {"app", "storage-and-settings", "chat-and-sync", "deckclip-with-app", "unit-tests"}
TRUSTED_BLOBS = {".github/workflows/ci.yml": "blob-ci", "scripts/ci/checks.py": "blob-checks"}


class FakeClient:
    def __init__(
        self,
        runs,
        plans,
        jobs_by_run,
        artifacts_by_run=None,
        tree_blobs_by_sha=None,
        pulls_by_sha=None,
        issue_events_by_pr=None,
        commits=None,
        check_runs_by_commit=None,
    ):
        self.runs = runs
        self.plans = plans
        self.jobs_by_run = jobs_by_run
        self.artifacts_by_run = artifacts_by_run or {}
        self.tree_blobs_by_sha = tree_blobs_by_sha or {}
        self.pulls_by_sha = pulls_by_sha or {}
        self.issue_events_by_pr = issue_events_by_pr if issue_events_by_pr is not None else {}
        self.commits = commits or []
        self.check_runs_by_commit = check_runs_by_commit or {}
        self.downloaded_run_ids = []
        self.poll_count = 0

    def list_workflow_runs(self, workflow_file, per_page=50):
        return list(self.runs)

    def get_workflow_run(self, run_id):
        for run in self.runs:
            if run["id"] == run_id:
                return run
        return {}

    def list_commits(self, sha, per_page=60):
        return list(self.commits)

    def list_commit_check_runs(self, sha, check_name):
        return list(self.check_runs_by_commit.get((sha, check_name), []))

    def list_commit_pulls(self, sha):
        return list(self.pulls_by_sha.get(sha, []))

    def list_issue_events(self, pr_number):
        if pr_number in self.issue_events_by_pr:
            value = self.issue_events_by_pr[pr_number]
            return None if value is None else list(value)
        return []

    def list_plan_artifacts(self, artifact_name, per_page=50):
        return {
            run_id: {
                "id": run_id * 10,
                "expired": False,
                "size_in_bytes": 1024,
                "archive_download_url": f"https://api.github.com/repos/yuzeguitarist/Deck/actions/artifacts/{run_id}/zip",
            }
            for run_id in self.plans
        }

    def download_plan(self, artifact):
        run_id = artifact["id"] // 10
        self.downloaded_run_ids.append(run_id)
        return history._validate_plan(self.plans.get(run_id))

    def list_run_jobs(self, run_id, *, use_cache=True):
        self.poll_count += 1
        jobs = self.jobs_by_run.get(run_id, [])
        return jobs(self.poll_count) if callable(jobs) else list(jobs)

    def list_run_artifacts(self, run_id):
        return list(self.artifacts_by_run.get(run_id, []))

    def get_tree_blobs(self, sha, paths):
        blobs = self.tree_blobs_by_sha.get(sha)
        if blobs is None:
            return None
        return {p: blobs[p] for p in paths if p in blobs}


def make_run(
    run_id,
    run_number,
    *,
    status="completed",
    conclusion="success",
    event="pull_request",
    repo="yuzeguitarist/Deck",
    branch="feat",
    pr=42,
    tree_id="tree1",
    head_sha=None,
    created_at="2026-12-10T01:30:00Z",
    base_ref="main",
):
    return {
        "id": run_id,
        "run_number": run_number,
        "status": status,
        "conclusion": conclusion,
        "event": event,
        "created_at": created_at,
        "head_branch": branch,
        "head_sha": head_sha or f"sha-{run_id}",
        "head_repository": {"full_name": repo} if repo is not None else None,
        "head_commit": {"tree_id": tree_id},
        "pull_requests": [{"number": pr, "base": {"ref": base_ref}}] if pr is not None else [],
        "html_url": f"https://github.com/yuzeguitarist/Deck/actions/runs/{run_id}",
    }


def make_job(job_id, name, *, status="completed", conclusion="success"):
    return {
        "id": job_id,
        "name": name,
        "status": status,
        "conclusion": conclusion,
        "html_url": f"https://github.com/yuzeguitarist/Deck/actions/runs/1/job/{job_id}",
    }


class SecurityIsolationTests(unittest.TestCase):
    def test_deleted_fork_with_forged_plan_pr_cannot_poison_victim_pr(self):
        # Deleted fork -> GitHub returns head_repository: None; attacker forged plan["pr"] = 42.
        attacker_run = make_run(101, 10, repo=None, branch="evil", pr=None, tree_id="tree-v")
        plans = {101: {"pr": 42, "tree_id": "tree-v", "run": ["app"], "keys": {"app": "k-app"}}}
        jobs = {101: [make_job(1, "Choose the checks"), make_job(2, "App build")]}
        client = FakeClient([attacker_run], plans, jobs)
        ctx = history.RunContext(
            repo="yuzeguitarist/Deck", workflow_file="ci.yml", artifact_name="ci-plan",
            event="pull_request", run_id=102, run_number=11,
            head_repo="yuzeguitarist/Deck", head_ref="victim-branch", pr_number=42, token="tok",
        )
        res = history.resolve_history(
            {"app": "x"}, {"app": "k-app"}, JOB_NAMES, tree_id="tree-v", ctx=ctx, client=client,
            planner_job_name="Choose the checks",
        )
        self.assertEqual(res["reused"], {})
        self.assertEqual(res["adopted"], {})
        self.assertEqual(res["run"], ["app"])
        # Pre-filter must prevent even downloading the untrusted plan artifact.
        self.assertEqual(client.downloaded_run_ids, [])

    def test_unreviewed_same_repo_branch_cannot_poison_another_pr_or_main_with_modified_ci(self):
        rogue_branch_run = make_run(201, 20, event="pull_request", repo="yuzeguitarist/Deck", branch="tmp", pr=99, head_sha="sha-tmp")
        plans = {201: {"tree_id": "t1", "run": ["app"], "keys": {"app": "k-app"}}}
        jobs = {201: [make_job(1, "Choose the checks"), make_job(2, "App build")]}

        # Victim PR #42 MUST NOT trust unreviewed sibling PR #99.
        client_pr = FakeClient([rogue_branch_run], plans, jobs)
        pr_ctx = history.RunContext(
            repo="yuzeguitarist/Deck", workflow_file="ci.yml", artifact_name="ci-plan",
            event="pull_request", run_id=202, run_number=21,
            head_repo="yuzeguitarist/Deck", head_ref="victim", pr_number=42, token="tok",
        )
        res_pr = history.resolve_history(
            {"app": "x"}, {"app": "k-app"}, JOB_NAMES, tree_id="t1", ctx=pr_ctx, client=client_pr,
        )
        self.assertEqual(res_pr["reused"], {})
        self.assertEqual(client_pr.downloaded_run_ids, [])

        # Push to `main` MUST NOT trust PR #99 targeting a tampered non-main base branch (even if head_sha is clean).
        client_evil_base = FakeClient(
            [rogue_branch_run], plans, jobs,
            tree_blobs_by_sha={"sha-tmp": TRUSTED_BLOBS, "sha-evil-base": {".github/workflows/ci.yml": "evil", "scripts/ci/checks.py": "blob-checks"}},
            pulls_by_sha={"sha-tmp": [{"head": {"sha": "sha-tmp"}, "base": {"ref": "evil-base", "sha": "sha-evil-base"}, "merged_at": "2026-12-10T01:00:00Z"}]},
        )
        main_ctx = history.RunContext(
            repo="yuzeguitarist/Deck", workflow_file="ci.yml", artifact_name="ci-plan",
            event="push", run_id=203, run_number=22,
            head_repo="yuzeguitarist/Deck", head_ref="main", pr_number=None, token="tok",
        )
        res_evil_base = history.resolve_history(
            {"app": "x"}, {"app": "k-app"}, JOB_NAMES, tree_id="t1", ctx=main_ctx, client=client_evil_base,
            trusted_ci_blobs=TRUSTED_BLOBS,
        )
        self.assertEqual(res_evil_base["reused"], {})

        # Push to `main` MUST NOT trust a retargeted PR run created before `base_ref_changed` (even if current base is `main`).
        client_retargeted = FakeClient(
            [rogue_branch_run], plans, jobs,
            tree_blobs_by_sha={"sha-tmp": TRUSTED_BLOBS, "sha-main-base": TRUSTED_BLOBS},
            pulls_by_sha={"sha-tmp": [{
                "number": 99,
                "created_at": "2026-12-10T01:00:00Z",
                "head": {"sha": "sha-tmp"},
                "base": {"ref": "main", "sha": "sha-main-base"},
                "merged_at": "2026-12-10T02:00:00Z",
            }]},
            issue_events_by_pr={99: [{"event": "base_ref_changed", "created_at": "2026-12-10T01:45:00Z"}]},
        )
        for ev_name in ("push", "merge_group"):
            ctx_check = history.RunContext(
                repo="yuzeguitarist/Deck", workflow_file="ci.yml", artifact_name="ci-plan",
                event=ev_name, run_id=203, run_number=22,
                head_repo="yuzeguitarist/Deck", head_ref="main", pr_number=None, token="tok",
            )
            self.assertEqual(
                history.resolve_history({"app": "x"}, {"app": "k-app"}, JOB_NAMES, tree_id="t1", ctx=ctx_check, client=client_retargeted, trusted_ci_blobs=TRUSTED_BLOBS)["reused"],
                {},
                ev_name,
            )

        # A fresh run created STRICTLY AFTER `base_ref_changed` IS trusted.
        after_retarget_run = make_run(
            204, 23, event="pull_request", repo="yuzeguitarist/Deck", branch="tmp", pr=99,
            head_sha="sha-tmp", created_at="2026-12-10T01:50:00Z",
        )
        client_after_retarget = FakeClient(
            [after_retarget_run], {204: plans[201]}, {204: jobs[201]},
            tree_blobs_by_sha={"sha-tmp": TRUSTED_BLOBS, "sha-main-base": TRUSTED_BLOBS},
            pulls_by_sha={"sha-tmp": [{
                "number": 99,
                "created_at": "2026-12-10T01:00:00Z",
                "head": {"sha": "sha-tmp"},
                "base": {"ref": "main", "sha": "sha-main-base"},
                "merged_at": "2026-12-10T02:00:00Z",
            }]},
            issue_events_by_pr={99: [{"event": "base_ref_changed", "created_at": "2026-12-10T01:45:00Z"}]},
        )
        self.assertIn(
            "app",
            history.resolve_history({"app": "x"}, {"app": "k-app"}, JOB_NAMES, tree_id="t1", ctx=main_ctx, client=client_after_retarget, trusted_ci_blobs=TRUSTED_BLOBS)["reused"],
        )

        # Push to `main` MUST NOT trust unmerged PR #99 even when targeting `main`.
        client_unmerged = FakeClient(
            [rogue_branch_run], plans, jobs,
            tree_blobs_by_sha={"sha-tmp": TRUSTED_BLOBS, "sha-main-base": TRUSTED_BLOBS},
            pulls_by_sha={"sha-tmp": [{
                "number": 99,
                "created_at": "2026-12-10T01:00:00Z",
                "head": {"sha": "sha-tmp"},
                "base": {"ref": "main", "sha": "sha-main-base"},
                "merged_at": None,
            }]},
        )
        self.assertEqual(
            history.resolve_history({"app": "x"}, {"app": "k-app"}, JOB_NAMES, tree_id="t1", ctx=main_ctx, client=client_unmerged, trusted_ci_blobs=TRUSTED_BLOBS)["reused"],
            {},
        )

        # Push to `main` DOES trust a merged same-repo PR targeting `main` whose head & base CI blobs match `main`...
        client_main_ok = FakeClient(
            [rogue_branch_run], plans, jobs,
            artifacts_by_run={201: [{"name": "Deck.app.tar.zst", "expired": False}]},
            tree_blobs_by_sha={"sha-tmp": TRUSTED_BLOBS, "sha-main-base": TRUSTED_BLOBS},
            pulls_by_sha={"sha-tmp": [{
                "number": 99,
                "created_at": "2026-12-10T01:00:00Z",
                "head": {"sha": "sha-tmp"},
                "base": {"ref": "main", "sha": "sha-main-base"},
                "merged_at": "2026-12-10T02:00:00Z",
            }]},
        )
        res_ok = history.resolve_history(
            {"app": "x"}, {"app": "k-app"}, JOB_NAMES, tree_id="t1", ctx=main_ctx, client=client_main_ok,
            trusted_ci_blobs=TRUSTED_BLOBS,
        )
        self.assertEqual(res_ok["reused"]["app"]["source"], "tree")
        self.assertEqual(res_ok["run"], [])

        # ...but `push` to `main` NEVER downloads a `Deck.app` binary from a non-main run for downstream tests.
        res_bin = history.resolve_history(
            {"app": "x", "deckclip-with-app": "x"},
            {"app": "k-app", "deckclip-with-app": "k-dc-new"},
            JOB_NAMES, tree_id="t2", ctx=main_ctx, client=client_main_ok,
            need_app={"deckclip-with-app"}, trusted_ci_blobs=TRUSTED_BLOBS,
        )
        self.assertEqual(res_bin["run"], ["app", "deckclip-with-app"])
        self.assertEqual(res_bin["app_run_id"], "")

    def test_is_same_pr_does_not_conflate_recycled_branch_when_pull_requests_names_other_pr(self):
        old_pr_run = make_run(250, 25, event="pull_request", repo="yuzeguitarist/Deck", branch="feat", pr=10)
        ctx = history.RunContext(
            repo="yuzeguitarist/Deck", workflow_file="ci.yml", artifact_name="ci-plan",
            event="pull_request", run_id=251, run_number=26,
            head_repo="yuzeguitarist/Deck", head_ref="feat", pr_number=11, token="tok",
        )
        self.assertFalse(history.is_same_pr(old_pr_run, ctx))

    def test_download_plan_rejects_zip_bomb_and_malformed_schema(self):
        client = history.GitHubClient("yuzeguitarist/Deck", "tok")
        # Oversized artifact metadata rejected before any network call.
        self.assertIsNone(client.download_plan({"size_in_bytes": history.MAX_PLAN_ARTIFACT_BYTES + 1, "archive_download_url": "https://api.github.com/x"}))

        # Zip bomb exceeding MAX_PLAN_JSON_BYTES uncompressed.
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.writestr("ci-plan.json", '{"keys":{"a":"' + ("x" * (history.MAX_PLAN_JSON_BYTES + 100)) + '"}}')
        bomb_bytes = buf.getvalue()
        with mock.patch.object(history, "api_request", return_value=bomb_bytes):
            self.assertIsNone(client.download_plan({"size_in_bytes": len(bomb_bytes), "archive_download_url": "https://api.github.com/x"}))

        # Malformed schema (`run: None`) rejected cleanly without TypeError.
        bad_json = json.dumps({"keys": {"app": "k"}, "run": None}).encode()
        with mock.patch.object(history, "api_request", return_value=bad_json):
            self.assertIsNone(client.download_plan({"size_in_bytes": len(bad_json), "archive_download_url": "https://api.github.com/x"}))

    def test_redirect_handler_blocks_http_downgrade_and_strips_cross_host_auth(self):
        handler = history._SecureRedirectHandler()
        req = urllib.request.Request(
            "https://api.github.com/repos/a/b/actions/artifacts/1/zip",
            headers={"Authorization": "Bearer secret"},
        )
        with self.assertRaises(urllib.error.HTTPError):
            handler.redirect_request(req, None, 302, "Found", {}, "http://api.github.com/downgrade")
        cross = handler.redirect_request(req, None, 302, "Found", {}, "https://pipelines.actions.githubusercontent.com/blob")
        self.assertNotIn("Authorization", cross.headers)
        self.assertNotIn("Authorization", cross.unredirected_hdrs)
        same = handler.redirect_request(req, None, 302, "Found", {}, "https://api.github.com/other")
        self.assertEqual(same.headers.get("Authorization"), "Bearer secret")


class ConcurrencyAndAdoptionTests(unittest.TestCase):
    def test_reuses_completed_checks_on_subsequent_pr_push(self):
        run1 = make_run(101, 10, pr=42)
        plans = {101: {"tree_id": "tree1", "run": ["app", "unit-tests", "rust-tests"], "keys": {"app": "k-app", "unit-tests": "k-unit", "rust-tests": "k-rust-1"}}}
        jobs = {101: [make_job(1, "Choose the checks"), make_job(2, "App build"), make_job(3, "Swift unit tests"), make_job(4, "Rust tests")]}
        client = FakeClient([run1], plans, jobs)
        ctx = history.RunContext(
            repo="yuzeguitarist/Deck", workflow_file="ci.yml", artifact_name="ci-plan",
            event="pull_request", run_id=102, run_number=11,
            head_repo="yuzeguitarist/Deck", head_ref="feat", pr_number=42, token="tok",
        )
        res = history.resolve_history(
            {"app": "x", "unit-tests": "x", "rust-tests": "x", "dependency-review": "x"},
            {"app": "k-app", "unit-tests": "k-unit", "rust-tests": "k-rust-2", "dependency-review": "k-dep"},
            JOB_NAMES, tree_id="tree2", ctx=ctx, client=client,
            planner_job_name="Choose the checks", non_reusable={"dependency-review"},
        )
        self.assertEqual(set(res["reused"]), {"app", "unit-tests"})
        self.assertEqual(res["run"], ["rust-tests", "dependency-review"])

    def test_skipped_and_reused_jobs_do_not_require_metadata_lookups(self):
        client = FakeClient([make_run(101, 10)], {
            101: {"run": ["rust-tests"], "keys": {"app": "k-app", "rust-tests": "old"}},
        }, {})
        ctx = history.RunContext(
            repo="yuzeguitarist/Deck", workflow_file="ci.yml", artifact_name="ci-plan",
            event="pull_request", run_id=102, run_number=11,
            head_repo="yuzeguitarist/Deck", head_ref="feat", pr_number=42, token="tok",
        )
        result = history.resolve_history(
            ["app", "rust-tests"], {"app": "k-app", "rust-tests": "new"}, JOB_NAMES,
            tree_id="tree2", ctx=ctx, client=client,
        )
        self.assertEqual(result["run"], ["app", "rust-tests"])
        self.assertEqual(client.poll_count, 0)

    def test_post_upload_changes_cancellation_race_never_adopts_dead_run(self):
        # Run 1 uploaded ci-plan right before `Choose the checks` got cancelled in Post checkout.
        run1 = make_run(301, 30, status="in_progress", conclusion=None, pr=42)
        plans = {301: {"tree_id": "t1", "run": ["app", "unit-tests"], "keys": {"app": "k-app", "unit-tests": "k-unit"}}}
        jobs = {301: [make_job(1, "Choose the checks", status="completed", conclusion="cancelled")]}
        client = FakeClient([run1], plans, jobs)
        ctx = history.RunContext(
            repo="yuzeguitarist/Deck", workflow_file="ci.yml", artifact_name="ci-plan",
            event="pull_request", run_id=302, run_number=31,
            head_repo="yuzeguitarist/Deck", head_ref="feat", pr_number=42, token="tok",
        )
        res = history.resolve_history(
            {"app": "x", "unit-tests": "x"}, {"app": "k-app", "unit-tests": "k-unit"},
            JOB_NAMES, tree_id="t1", ctx=ctx, client=client, planner_job_name="Choose the checks",
        )
        self.assertEqual(res["adopted"], {})
        self.assertEqual(res["run"], ["app", "unit-tests"])
        self.assertEqual(res["cancel_runs"], [301])

    def test_doomed_sync_models_shard_prevents_pending_adoption(self):
        run1 = make_run(311, 30, status="in_progress", conclusion=None, pr=42)
        plans = {311: {"tree_id": "t1", "run": ["sync-models"], "keys": {"sync-models": "k-tla"}}}
        jobs = {
            311: [
                make_job(1, "Choose the checks"),
                make_job(2, "TLA+ models (Switch)", status="completed", conclusion="failure"),
                make_job(3, "TLA+ models (Relay-two)", status="in_progress", conclusion=None),
            ]
        }
        client = FakeClient([run1], plans, jobs)
        ctx = history.RunContext(
            repo="yuzeguitarist/Deck", workflow_file="ci.yml", artifact_name="ci-plan",
            event="pull_request", run_id=312, run_number=31,
            head_repo="yuzeguitarist/Deck", head_ref="feat", pr_number=42, token="tok",
        )
        res = history.resolve_history(
            {"sync-models": "x"}, {"sync-models": "k-tla"},
            JOB_NAMES, tree_id="t1", ctx=ctx, client=client, planner_job_name="Choose the checks",
        )
        self.assertEqual(res["adopted"], {})
        self.assertEqual(res["run"], ["sync-models"])
        self.assertEqual(res["cancel_runs"], [311])

    def test_inflight_adoption_keeps_unchanged_run_alive_and_awaits_app(self):
        run1 = make_run(321, 30, status="in_progress", conclusion=None, pr=42)
        plans = {
            321: {
                "tree_id": "tree1",
                "run": ["app", "storage-and-settings", "deckclip-with-app", "unit-tests", "rust-tests"],
                "keys": {
                    "app": "k-app",
                    "storage-and-settings": "k-app",
                    "deckclip-with-app": "k-dcapp-1",
                    "unit-tests": "k-unit",
                    "rust-tests": "k-rust-1",
                },
            }
        }
        jobs = {
            321: [
                make_job(1, "Choose the checks"),
                make_job(2, "App build", status="in_progress", conclusion=None),
                make_job(3, "Swift unit tests", status="in_progress", conclusion=None),
                make_job(4, "Rust tests", status="in_progress", conclusion=None),
            ]
        }
        client = FakeClient([run1], plans, jobs)
        ctx = history.RunContext(
            repo="yuzeguitarist/Deck", workflow_file="ci.yml", artifact_name="ci-plan",
            event="pull_request", run_id=322, run_number=31,
            head_repo="yuzeguitarist/Deck", head_ref="feat", pr_number=42, token="tok",
        )
        res = history.resolve_history(
            {"app": "x", "storage-and-settings": "x", "deckclip-with-app": "x", "unit-tests": "x", "rust-tests": "x"},
            {
                "app": "k-app",
                "storage-and-settings": "k-app",
                "deckclip-with-app": "k-dcapp-2",
                "unit-tests": "k-unit",
                "rust-tests": "k-rust-2",
            },
            JOB_NAMES, tree_id="tree2", ctx=ctx, client=client,
            planner_job_name="Choose the checks",
            need_app={"storage-and-settings", "chat-and-sync", "deckclip-with-app"},
            macos_checks=MACOS_CHECKS,
        )
        self.assertEqual(set(res["adopted"]), {"app", "storage-and-settings", "unit-tests"})
        self.assertEqual(res["run"], ["deckclip-with-app", "rust-tests"])
        self.assertEqual(res["await_app"]["run_id"], 321)
        self.assertEqual(res["app_run_id"], "321")
        self.assertEqual(res["cancel_runs"], [])

    def test_stale_macos_downstream_guard_drops_linux_adoption_and_cancels_run(self):
        # Run 1 finished `app` and is burning macOS slots on stale `storage-and-settings` while running `rust-tests`.
        # Push 2 changes `Deck/`: must drop `rust-tests` adoption so Run 1 is cancelled to free macOS slots.
        run1 = make_run(501, 50, status="in_progress", conclusion=None, pr=42)
        plans = {501: {"tree_id": "t1", "run": ["app", "storage-and-settings", "rust-tests"], "keys": {"app": "k-app-1", "storage-and-settings": "k-app-1", "rust-tests": "k-rust"}}}
        jobs = {
            501: [
                make_job(1, "Choose the checks"),
                make_job(2, "App build", status="completed", conclusion="success"),
                make_job(3, "Storage, search and settings", status="in_progress", conclusion=None),
                make_job(4, "Rust tests", status="in_progress", conclusion=None),
            ]
        }
        client = FakeClient([run1], plans, jobs)
        ctx = history.RunContext(
            repo="yuzeguitarist/Deck", workflow_file="ci.yml", artifact_name="ci-plan",
            event="pull_request", run_id=502, run_number=51,
            head_repo="yuzeguitarist/Deck", head_ref="feat", pr_number=42, token="tok",
        )
        res = history.resolve_history(
            {"app": "x", "storage-and-settings": "x", "rust-tests": "x"},
            {"app": "k-app-2", "storage-and-settings": "k-app-2", "rust-tests": "k-rust"},
            JOB_NAMES, tree_id="t2", ctx=ctx, client=client,
            planner_job_name="Choose the checks", macos_checks=MACOS_CHECKS,
        )
        self.assertEqual(res["adopted"], {})
        self.assertEqual(res["run"], ["app", "storage-and-settings", "rust-tests"])
        self.assertEqual(res["cancel_runs"], [501])

    def test_push_to_main_never_adopts_inflight_runs(self):
        active_pr = make_run(601, 60, status="in_progress", conclusion=None, event="pull_request", branch="feat", pr=42)
        plans = {601: {"tree_id": "t1", "run": ["app"], "keys": {"app": "k-app"}}}
        jobs = {601: [make_job(1, "Choose the checks"), make_job(2, "App build", status="in_progress", conclusion=None)]}
        client = FakeClient([active_pr], plans, jobs, tree_blobs_by_sha={"sha-601": TRUSTED_BLOBS})
        ctx = history.RunContext(
            repo="yuzeguitarist/Deck", workflow_file="ci.yml", artifact_name="ci-plan",
            event="push", run_id=602, run_number=61,
            head_repo="yuzeguitarist/Deck", head_ref="main", pr_number=None, token="tok",
        )
        res = history.resolve_history(
            {"app": "x"}, {"app": "k-app"}, JOB_NAMES, tree_id="t1", ctx=ctx, client=client,
            planner_job_name="Choose the checks", trusted_ci_blobs=TRUSTED_BLOBS,
        )
        self.assertEqual(res["adopted"], {})
        self.assertEqual(res["run"], ["app"])


class WaitAndReleaseVerificationTests(unittest.TestCase):
    def test_poll_adopted_jobs_succeeds_and_detects_failure(self):
        def jobs_progression(poll):
            if poll == 1:
                return [make_job(1, "App build", status="in_progress", conclusion=None)]
            return [make_job(1, "App build", status="completed", conclusion="success")]

        client = FakeClient([make_run(701, 70, status="in_progress", conclusion=None)], {}, {701: jobs_progression})
        satisfied, problems = wait_checks.poll_adopted_jobs(
            {"app": {"run_id": 701, "job_name": "App build", "url": "u"}},
            client, poll_seconds=0, sleep_fn=lambda _: None,
        )
        self.assertEqual(problems, [])
        self.assertIn("app", satisfied)

        bad_client = FakeClient(
            [make_run(702, 71, status="completed", conclusion="failure")], {},
            {702: [make_job(1, "App build", status="completed", conclusion="failure")]},
        )
        _, bad_problems = wait_checks.poll_adopted_jobs(
            {"app": {"run_id": 702, "job_name": "App build", "url": "u"}},
            bad_client, poll_seconds=0, sleep_fn=lambda _: None,
        )
        self.assertEqual(len(bad_problems), 1)
        self.assertIn("failure", bad_problems[0])

    def test_verify_release_checks_accepts_merged_pr_and_hardens_fallback(self):
        entries = checks.ls_tree("HEAD")
        workflow_text = (checks.ROOT / checks.WORKFLOW_PATH).read_text(encoding="utf-8")
        keys = checks.compute_check_keys(entries, workflow_text, mode="pr")
        ci_blobs = checks.tree_blobs_for(entries, checks.MACHINERY)

        unmerged_pr = make_run(901, 90, event="pull_request", branch="feat-unmerged", pr=88, head_sha="sha-unmerged")
        merged_pr = make_run(902, 91, event="pull_request", branch="feat-merged", pr=89, head_sha="sha-merged")
        main_run = make_run(903, 92, event="push", branch="main", pr=None, head_sha="sha-prev")
        main_gh_run = make_run(904, 93, event="push", branch="main", pr=None, head_sha="sha-head")
        evil_pr_run = make_run(905, 94, event="pull_request", branch="evil", pr=90, head_sha="sha-prev")
        plans = {
            901: {"tree_id": "t", "run": ["app", "unit-tests"], "keys": {"app": keys["app"], "unit-tests": keys["unit-tests"]}},
            902: {"tree_id": "t", "run": ["app"], "keys": {"app": keys["app"]}},
        }
        jobs = {
            901: [make_job(1, "App build"), make_job(2, "Swift unit tests")],
            902: [make_job(3, "App build")],
        }
        check_runs = {
            ("sha-head", "Git hygiene"): [
                {"id": 10, "conclusion": "failure", "app": {"slug": "github-actions"}, "details_url": "https://github.com/yuzeguitarist/Deck/actions/runs/904/job/1"},
                {"id": 20, "conclusion": "success", "app": {"slug": "github-actions"}, "details_url": "https://github.com/yuzeguitarist/Deck/actions/runs/904/job/2"},
            ],
            ("sha-head", "Rust tests"): [
                {"id": 30, "conclusion": "success", "app": None, "details_url": "https://github.com/yuzeguitarist/Deck/actions/runs/904/job/3"},
                {"id": 31, "conclusion": "skipped", "app": {"slug": "github-actions"}, "details_url": "https://github.com/yuzeguitarist/Deck/actions/runs/904/job/4"},
            ],
            ("sha-prev", "Rust tests"): [
                {"id": 11, "conclusion": "failure", "app": {"slug": "github-actions"}, "details_url": "https://github.com/yuzeguitarist/Deck/actions/runs/903/job/5"},
                {"id": 22, "conclusion": "success", "app": {"slug": "github-actions"}, "details_url": "https://github.com/yuzeguitarist/Deck/actions/runs/903/job/6"},
                # Higher-id check-run from a non-main PR must be ignored by the main-branch provenance check.
                {"id": 99, "conclusion": "failure", "app": {"slug": "github-actions"}, "details_url": "https://github.com/yuzeguitarist/Deck/actions/runs/905/job/7"},
            ],
        }
        client = FakeClient(
            [unmerged_pr, merged_pr, main_run, main_gh_run, evil_pr_run],
            plans,
            jobs,
            tree_blobs_by_sha={"sha-merged": ci_blobs, "sha-main-base": ci_blobs, "sha-unmerged": ci_blobs},
            pulls_by_sha={
                "sha-unmerged": [{
                    "number": 88,
                    "created_at": "2026-12-10T01:00:00Z",
                    "head": {"sha": "sha-unmerged"},
                    "base": {"ref": "main", "sha": "sha-main-base"},
                    "merged_at": None,
                }],
                "sha-merged": [{
                    "number": 89,
                    "created_at": "2026-12-10T01:00:00Z",
                    "head": {"sha": "sha-merged"},
                    "base": {"ref": "main", "sha": "sha-main-base"},
                    "merged_at": "2026-12-10T03:00:00Z",
                }],
            },
            commits=["sha-head", "sha-prev"],
            check_runs_by_commit=check_runs,
        )

        # Merged PR verifies App build, main fallback verifies Rust tests, HEAD verifies Git hygiene.
        failures = wait_checks.verify_release_checks(
            ["App build", "Rust tests", "Git hygiene"],
            repo="yuzeguitarist/Deck", sha="sha-head", token="tok",
            client=client, entries=entries, workflow_text=workflow_text,
            ancestor_key_matcher=lambda commit, cid, key: commit == "sha-prev" and cid == "rust-tests",
        )
        self.assertEqual(failures, [])

        # Unmerged PR MUST NOT verify Swift unit tests.
        failures_unmerged = wait_checks.verify_release_checks(
            ["Swift unit tests"],
            repo="yuzeguitarist/Deck", sha="sha-head", token="tok",
            client=client, entries=entries, workflow_text=workflow_text,
        )
        self.assertEqual(len(failures_unmerged), 1)

        # Mismatched ancestor key MUST fail release verification.
        failures_stale = wait_checks.verify_release_checks(
            ["Rust tests"],
            repo="yuzeguitarist/Deck", sha="sha-head", token="tok",
            client=client, entries=entries, workflow_text=workflow_text,
            ancestor_key_matcher=lambda commit, cid, key: False,
        )
        self.assertEqual(len(failures_stale), 1)
        self.assertIn("does not match HEAD content key", failures_stale[0])

        # Missing `app.slug` fails closed (never passes Git hygiene).
        client_no_app = FakeClient(
            [main_gh_run], {}, {}, commits=["sha-head"],
            check_runs_by_commit={("sha-head", "Git hygiene"): [{"id": 50, "conclusion": "success", "details_url": "https://github.com/yuzeguitarist/Deck/actions/runs/904/job/1"}]},
        )
        self.assertEqual(
            len(wait_checks.verify_release_checks(["Git hygiene"], repo="yuzeguitarist/Deck", sha="sha-head", token="tok", client=client_no_app, entries=entries, workflow_text=workflow_text)),
            1,
        )


if __name__ == "__main__":
    unittest.main()
