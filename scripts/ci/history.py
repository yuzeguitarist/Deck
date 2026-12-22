#!/usr/bin/env python3
"""Reuse verified CI results by content key, adopt unchanged in-flight PR jobs, and identify obsolete runs.

Security & soundness invariants:
- Authorization/trust decisions ONLY inspect GitHub-authenticated workflow run metadata (never self-reported
  fields inside downloaded `ci-plan` / `codeql-plan` JSON).
- Untrusted runs are filtered out BEFORE sorting, capping candidates, or downloading any artifact.
- Artifact downloads and zip decompression enforce strict byte limits and HTTPS-only redirects.
- `release.yml` trusts ONLY completed runs on protected `main`.
- `push` to `main` / `merge_group` trusts completed runs on `main` plus same-repo PR runs whose workflow &
  `scripts/ci/` blobs match `HEAD` (verified via GitHub's Git Trees API), never downloads `Deck.app` from
  non-`main` runs, and never adopts in-flight runs.
- `pull_request` trusts completed runs on `main` and strictly GitHub-authenticated runs of the SAME PR.
- In-flight adoption requires the older run's planner job (`Choose the checks` / `Choose CodeQL languages`)
  to have completed with `success`, preventing false adoption from a run cancelled during checkout cleanup.
"""

from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from datetime import datetime
import io
import json
import os
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile

API_BASE = os.environ.get("GITHUB_API_URL", "https://api.github.com").rstrip("/")
ACTIVE_STATUSES = frozenset({"queued", "in_progress", "waiting", "pending", "requested"})
MAIN_EVENTS = frozenset({"push", "merge_group", "schedule", "workflow_dispatch"})
MAX_CANDIDATE_PLANS = 18
MAX_PLAN_ARTIFACT_BYTES = 256 * 1024
MAX_PLAN_JSON_BYTES = 512 * 1024
HTTP_TIMEOUT = 20


@dataclass(frozen=True)
class RunContext:
    repo: str
    workflow_file: str
    artifact_name: str
    event: str
    run_id: int
    run_number: int
    head_repo: str = ""
    head_ref: str = ""
    pr_number: int | None = None
    token: str = ""
    default_branch: str = "main"


class _SecureRedirectHandler(urllib.request.HTTPRedirectHandler):
    """Allow only HTTPS redirects and strip Authorization on any scheme/host change."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        old_parsed = urllib.parse.urlparse(req.full_url)
        new_parsed = urllib.parse.urlparse(newurl)
        if new_parsed.scheme.lower() != "https":
            raise urllib.error.HTTPError(newurl, code, "Refusing non-HTTPS redirect", headers, fp)
        redirected = super().redirect_request(req, fp, code, msg, headers, newurl)
        if redirected is None:
            return None
        if (old_parsed.scheme.lower(), old_parsed.netloc.lower()) != (
            new_parsed.scheme.lower(),
            new_parsed.netloc.lower(),
        ):
            for key in list(redirected.headers):
                if key.lower() == "authorization":
                    del redirected.headers[key]
            for key in list(redirected.unredirected_hdrs):
                if key.lower() == "authorization":
                    del redirected.unredirected_hdrs[key]
        return redirected


_OPENER = urllib.request.OpenerDirector()
_OPENER.add_handler(urllib.request.HTTPSHandler())
_OPENER.add_handler(_SecureRedirectHandler())
_OPENER.add_handler(urllib.request.HTTPDefaultErrorHandler())
_OPENER.add_handler(urllib.request.HTTPErrorProcessor())


def _is_api_host(url):
    api = urllib.parse.urlparse(API_BASE)
    target = urllib.parse.urlparse(url)
    return target.scheme.lower() == "https" and (
        api.scheme.lower(),
        api.netloc.lower(),
    ) == (target.scheme.lower(), target.netloc.lower())


def api_request(
    url,
    *,
    token="",
    method="GET",
    accept="application/vnd.github+json",
    raw=False,
    max_bytes=None,
    retries=2,
):
    """Perform an HTTPS GitHub API request with bounded reads and transient retry handling."""
    full_url = url if url.startswith("https://") else f"{API_BASE}/{url.lstrip('/')}"
    if not full_url.startswith("https://"):
        raise ValueError(f"Refusing non-HTTPS URL: {full_url}")

    headers = {
        "Accept": accept,
        "User-Agent": "deck-ci-history",
        "X-GitHub-Api-Version": "2022-11-28",
    }
    if token and _is_api_host(full_url):
        headers["Authorization"] = f"Bearer {token}"

    last_error = None
    for attempt in range(retries + 1):
        request = urllib.request.Request(full_url, headers=headers, method=method)
        try:
            with _OPENER.open(request, timeout=HTTP_TIMEOUT) as response:
                if max_bytes is not None:
                    data = response.read(max_bytes + 1)
                    if len(data) > max_bytes:
                        raise ValueError(f"Response exceeded {max_bytes} byte limit")
                else:
                    data = response.read()
                if raw:
                    return data
                return json.loads(data.decode("utf-8")) if data else {}
        except urllib.error.HTTPError as error:
            last_error = error
            if error.code in (429, 500, 502, 503, 504) and attempt < retries:
                time.sleep(1.5 * (attempt + 1))
                continue
            raise
        except (urllib.error.URLError, TimeoutError) as error:
            last_error = error
            if attempt < retries:
                time.sleep(1.5 * (attempt + 1))
                continue
            raise
    raise last_error


def _validate_plan(plan):
    """Validate structure and types of a downloaded plan JSON before touching any field."""
    if not isinstance(plan, dict):
        return None
    keys = plan.get("keys")
    if not isinstance(keys, dict) or not all(isinstance(k, str) and isinstance(v, str) for k, v in keys.items()):
        return None
    run_list = plan.get("run", [])
    if not isinstance(run_list, list) or not all(isinstance(item, str) for item in run_list):
        return None
    tree_id = plan.get("tree_id")
    if tree_id is not None and not isinstance(tree_id, str):
        return None
    return plan


class GitHubClient:
    """Thin, easily mockable wrapper around the GitHub Actions REST endpoints used by CI."""

    def __init__(self, repo, token):
        self.repo = repo
        self.token = token
        self._jobs_cache = {}
        self._artifacts_cache = {}
        self._tree_blobs_cache = {}
        self._commit_pulls_cache = {}
        self._issue_events_cache = {}

    def list_workflow_runs(self, workflow_file, per_page=50):
        data = api_request(
            f"repos/{self.repo}/actions/workflows/{urllib.parse.quote(workflow_file)}/runs?per_page={per_page}",
            token=self.token,
        )
        return data.get("workflow_runs", [])

    def get_workflow_run(self, run_id):
        return api_request(f"repos/{self.repo}/actions/runs/{run_id}", token=self.token)

    def list_commits(self, sha, per_page=60):
        data = api_request(
            f"repos/{self.repo}/commits?sha={urllib.parse.quote(sha)}&per_page={per_page}",
            token=self.token,
        )
        return [item["sha"] for item in data if isinstance(item, dict) and item.get("sha")]

    def list_commit_check_runs(self, sha, check_name):
        data = api_request(
            f"repos/{self.repo}/commits/{urllib.parse.quote(sha)}/check-runs"
            f"?check_name={urllib.parse.quote(check_name)}&per_page=100",
            token=self.token,
        )
        return data.get("check_runs", [])

    def list_commit_pulls(self, sha):
        if sha in self._commit_pulls_cache:
            return self._commit_pulls_cache[sha]
        try:
            data = api_request(
                f"repos/{self.repo}/commits/{urllib.parse.quote(sha)}/pulls?per_page=30",
                token=self.token,
            )
            pulls = data if isinstance(data, list) else []
        except Exception:
            pulls = []
        self._commit_pulls_cache[sha] = pulls
        return pulls

    def list_issue_events(self, pr_number):
        """Return all issue events for `pr_number`, or None on failure (fail closed)."""
        if pr_number in self._issue_events_cache:
            return self._issue_events_cache[pr_number]
        events = []
        page = 1
        try:
            while True:
                batch = api_request(
                    f"repos/{self.repo}/issues/{int(pr_number)}/events?per_page=100&page={page}",
                    token=self.token,
                )
                if not isinstance(batch, list):
                    return None
                events.extend(batch)
                if len(batch) < 100:
                    break
                if page >= 20:
                    self._issue_events_cache[pr_number] = None
                    return None
                page += 1
        except Exception:
            self._issue_events_cache[pr_number] = None
            return None
        self._issue_events_cache[pr_number] = events
        return events

    def list_plan_artifacts(self, artifact_name, per_page=50):
        name = urllib.parse.quote(artifact_name)
        data = api_request(
            f"repos/{self.repo}/actions/artifacts?name={name}&per_page={per_page}",
            token=self.token,
        )
        by_run = {}
        for artifact in data.get("artifacts", []):
            if artifact.get("expired"):
                continue
            size = artifact.get("size_in_bytes", 0)
            if not isinstance(size, int) or size < 0 or size > MAX_PLAN_ARTIFACT_BYTES:
                continue
            run_id = (artifact.get("workflow_run") or {}).get("id")
            if run_id and run_id not in by_run:
                by_run[run_id] = artifact
        return by_run

    def download_plan(self, artifact):
        size = artifact.get("size_in_bytes", 0)
        if not isinstance(size, int) or size < 0 or size > MAX_PLAN_ARTIFACT_BYTES:
            return None
        url = artifact.get("archive_download_url")
        if not isinstance(url, str) or not url.startswith("https://"):
            return None
        try:
            payload = api_request(url, token=self.token, raw=True, max_bytes=MAX_PLAN_ARTIFACT_BYTES)
            if payload.startswith(b"{"):
                return _validate_plan(json.loads(payload.decode("utf-8")))
            with zipfile.ZipFile(io.BytesIO(payload)) as archive:
                for info in archive.infolist():
                    if not info.filename.endswith(".json"):
                        continue
                    if info.file_size > MAX_PLAN_JSON_BYTES:
                        return None
                    with archive.open(info) as stream:
                        raw_json = stream.read(MAX_PLAN_JSON_BYTES + 1)
                    if len(raw_json) > MAX_PLAN_JSON_BYTES:
                        return None
                    return _validate_plan(json.loads(raw_json.decode("utf-8")))
        except Exception:
            return None
        return None

    def list_run_jobs(self, run_id, *, use_cache=True):
        if use_cache and run_id in self._jobs_cache:
            return self._jobs_cache[run_id]
        jobs = []
        page = 1
        while True:
            data = api_request(
                f"repos/{self.repo}/actions/runs/{run_id}/jobs?per_page=100&page={page}",
                token=self.token,
            )
            batch = data.get("jobs", [])
            jobs.extend(batch)
            if len(batch) < 100 or len(jobs) >= data.get("total_count", 0):
                break
            page += 1
        if use_cache:
            self._jobs_cache[run_id] = jobs
        return jobs

    def list_run_artifacts(self, run_id):
        if run_id in self._artifacts_cache:
            return self._artifacts_cache[run_id]
        data = api_request(
            f"repos/{self.repo}/actions/runs/{run_id}/artifacts?per_page=50",
            token=self.token,
        )
        artifacts = data.get("artifacts", [])
        self._artifacts_cache[run_id] = artifacts
        return artifacts

    def get_tree_blobs(self, sha, paths):
        """Return `{path: blob_sha}` for the requested paths at commit `sha`, or None on failure."""
        cache_key = (sha, tuple(sorted(paths)))
        if cache_key in self._tree_blobs_cache:
            return self._tree_blobs_cache[cache_key]
        try:
            data = api_request(
                f"repos/{self.repo}/git/trees/{urllib.parse.quote(sha)}?recursive=1",
                token=self.token,
            )
            if data.get("truncated"):
                result = None
            else:
                wanted = set(paths)
                result = {
                    entry["path"]: entry["sha"]
                    for entry in data.get("tree", [])
                    if entry.get("type") == "blob" and entry.get("path") in wanted
                }
        except Exception:
            result = None
        self._tree_blobs_cache[cache_key] = result
        return result


def _run_head_repo(run):
    repo = run.get("head_repository")
    if not isinstance(repo, dict):
        return ""
    full_name = repo.get("full_name")
    return full_name if isinstance(full_name, str) else ""


def is_same_repo(run, ctx):
    run_repo = _run_head_repo(run)
    return bool(ctx.repo) and bool(run_repo) and run_repo == ctx.repo


def is_main_branch_run(run, ctx):
    """Whether `run` executed on the protected default branch of this repository."""
    return (
        is_same_repo(run, ctx)
        and run.get("head_branch") == ctx.default_branch
        and run.get("event") in MAIN_EVENTS
    )


def is_same_pr(run, ctx):
    """Whether `run` belongs to `ctx`'s PR using strictly GitHub-authenticated run metadata."""
    if ctx.pr_number is None:
        return False
    run_repo = _run_head_repo(run)
    if not ctx.head_repo or not run_repo or run_repo != ctx.head_repo:
        return False
    if run.get("event") != "pull_request":
        return False
    prs = run.get("pull_requests") or []
    if prs:
        return any(pr.get("number") == ctx.pr_number for pr in prs)
    return bool(ctx.head_ref) and run.get("head_branch") == ctx.head_ref


def is_candidate_run(run, ctx, *, allow_pr_on_main=True):
    """Pre-filter runs BEFORE downloading any plan artifact or spending API quota."""
    if run.get("id") == ctx.run_id:
        return False
    if ctx.event == "pull_request":
        return is_main_branch_run(run, ctx) or is_same_pr(run, ctx)
    if ctx.event in ("push", "merge_group"):
        if is_main_branch_run(run, ctx):
            return True
        return allow_pr_on_main and is_same_repo(run, ctx) and run.get("event") == "pull_request"
    return False


def _parse_iso_time(value):
    if not isinstance(value, str) or not value:
        return None
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None


def is_trusted_source(run, ctx, client, *, trusted_ci_blobs=None, allow_pr_on_main=True):
    """Whether completed job results from `run` may be reused by `ctx`."""
    if run.get("id") == ctx.run_id:
        return False
    if ctx.event == "pull_request":
        return is_main_branch_run(run, ctx) or is_same_pr(run, ctx)
    if ctx.event in ("push", "merge_group"):
        if is_main_branch_run(run, ctx):
            return True
        if not allow_pr_on_main or not (is_same_repo(run, ctx) and run.get("event") == "pull_request"):
            return False
        # Only trust a same-repo PR run on `main` / `merge_group` if GitHub confirms:
        # 1) Any PR metadata attached directly to the run targets `default_branch`,
        # 2) Every PR for `head_sha` targets `default_branch` (defeating tampered non-main base branches),
        # 3) On `push` (and release verification), at least one such PR is actually merged to `default_branch`,
        # 4) The run was created at/after each PR's `created_at` and STRICTLY AFTER any `base_ref_changed`
        #    event on that PR (defeating retargeted PRs that originally ran against an untrusted base branch),
        # 5) Both `head_sha` and every PR's `base.sha` have the exact same CI workflow/script blobs as HEAD.
        if not trusted_ci_blobs:
            return False
        run_prs = run.get("pull_requests") or []
        if any((pr.get("base") or {}).get("ref") != ctx.default_branch for pr in run_prs if isinstance(pr, dict)):
            return False
        run_created = _parse_iso_time(run.get("created_at"))
        if run_created is None:
            return False
        head_sha = run.get("head_sha")
        if not isinstance(head_sha, str) or not head_sha:
            return False
        pulls = client.list_commit_pulls(head_sha)
        matching_pulls = [
            pr for pr in pulls
            if isinstance(pr, dict) and (pr.get("head") or {}).get("sha") == head_sha
        ]
        if not matching_pulls:
            return False
        if any((pr.get("base") or {}).get("ref") != ctx.default_branch for pr in matching_pulls):
            return False
        if ctx.event == "push" and not any(pr.get("merged_at") for pr in matching_pulls):
            return False
        for pr in matching_pulls:
            pr_created = _parse_iso_time(pr.get("created_at"))
            if pr_created is None or run_created < pr_created:
                return False
            pr_number = pr.get("number")
            if not isinstance(pr_number, int) or pr_number <= 0:
                return False
            events = client.list_issue_events(pr_number)
            if events is None:
                return False
            for ev in events:
                if isinstance(ev, dict) and ev.get("event") == "base_ref_changed":
                    ev_time = _parse_iso_time(ev.get("created_at"))
                    if ev_time is None or run_created <= ev_time:
                        return False
        if client.get_tree_blobs(head_sha, trusted_ci_blobs.keys()) != trusted_ci_blobs:
            return False
        for pr in matching_pulls:
            base_sha = (pr.get("base") or {}).get("sha")
            if not isinstance(base_sha, str) or not base_sha:
                return False
            if client.get_tree_blobs(base_sha, trusted_ci_blobs.keys()) != trusted_ci_blobs:
                return False
        return True
    return False


def is_adoptable_inflight(run, ctx):
    """Whether active jobs from `run` may be adopted without deadlock or cancellation risk.

    Only PR runs adopt earlier active runs from the SAME PR (strictly smaller `run_number`).
    `push` to `main` and `merge_group` reuse completed results only — never in-flight jobs that
    could be cancelled externally or trap `rerun-failed-jobs`.
    """
    if ctx.event != "pull_request":
        return False
    if run.get("id") == ctx.run_id:
        return False
    if run.get("status") not in ACTIVE_STATUSES:
        return False
    if not ctx.run_number or run.get("run_number", 0) >= ctx.run_number:
        return False
    return is_same_pr(run, ctx)


def _job_map(jobs):
    """Index jobs by name, preferring the newest job id if multiple attempts/entries exist."""
    mapped = {}
    for job in sorted(jobs, key=lambda item: item.get("id", 0)):
        name = job.get("name")
        if name:
            mapped[name] = job
    return mapped


def _planner_succeeded(jobs_by_name, planner_job_name):
    if not planner_job_name:
        return True
    planner = jobs_by_name.get(planner_job_name)
    return bool(planner and planner.get("status") == "completed" and planner.get("conclusion") == "success")


def _pending_in_plan(check, run, plan, jobs_by_name, job_names, need_app, planner_job_name):
    """Whether `check` was scheduled in `run` and is still waiting on an active upstream job."""
    if run.get("status") not in ACTIVE_STATUSES:
        return False
    if not _planner_succeeded(jobs_by_name, planner_job_name):
        return False
    if check not in plan.get("run", []):
        return False
    if check in need_app:
        app_job = jobs_by_name.get(job_names.get("app", ""))
        if app_job and app_job.get("status") == "completed" and app_job.get("conclusion") != "success":
            return False
    if check == "sync-models":
        for name, job in jobs_by_name.items():
            if name.startswith("TLA+ models (") and job.get("status") == "completed" and job.get("conclusion") != "success":
                return False
    return True


def _candidate_priority(run, tree_id, ctx):
    same_pr = is_same_pr(run, ctx)
    on_main = is_main_branch_run(run, ctx)
    same_tree = bool(tree_id) and (run.get("head_commit") or {}).get("tree_id") == tree_id
    completed = run.get("status") == "completed"
    if same_pr:
        tier = 0 if completed else 1
    elif on_main and same_tree and completed:
        tier = 2
    elif on_main and completed:
        tier = 3
    elif same_tree and completed:
        tier = 4
    else:
        tier = 5
    return (tier, -run.get("run_number", 0), -run.get("id", 0))


def _has_live_artifact(client, run_id, artifact_name):
    try:
        artifacts = client.list_run_artifacts(run_id)
    except Exception:
        return False
    return any(a.get("name") == artifact_name and not a.get("expired") for a in artifacts)


def resolve_history(
    needed_checks,
    keys,
    job_names,
    *,
    tree_id,
    ctx,
    client,
    planner_job_name="",
    non_reusable=frozenset(),
    need_app=frozenset(),
    macos_checks=frozenset(),
    trusted_ci_blobs=None,
    allow_pr_on_main=True,
    allow_inflight=True,
    app_artifact_name="Deck.app.tar.zst",
    required_reuse_artifacts=None,
    max_candidates=MAX_CANDIDATE_PLANS,
    runs_per_page=50,
    artifacts_per_page=50,
):
    """Match needed checks against verified historical passes and active same-PR in-flight runs.

    Returns:
      - `reused`: `{check: {run_id, job_id, job_name, url, source, on_main}}`
      - `adopted`: `{check: {run_id, job_name, url}}`
      - `run`: ordered list of checks that must execute in the current run
      - `app_run_id`: run id supplying `Deck.app.tar.zst` when `app` is reused/adopted for downstream checks
      - `await_app`: `{run_id, job_name, url}` when downstream checks must wait for an in-flight `app`
      - `cancel_runs`: ordered list of obsolete same-PR run ids to cancel in a separate `actions: write` job
    """
    needed_list = list(needed_checks)
    reusable_targets = [check for check in needed_list if check not in non_reusable and check in keys]
    if not ctx.token or not ctx.repo:
        return {
            "reused": {},
            "adopted": {},
            "run": needed_list,
            "app_run_id": "",
            "await_app": {},
            "cancel_runs": [],
        }

    try:
        runs = client.list_workflow_runs(ctx.workflow_file, per_page=runs_per_page)
        plan_artifacts = client.list_plan_artifacts(ctx.artifact_name, per_page=artifacts_per_page) if reusable_targets else {}
    except Exception:
        return {
            "reused": {},
            "adopted": {},
            "run": needed_list,
            "app_run_id": "",
            "await_app": {},
            "cancel_runs": [],
        }

    # Pre-filter strictly by GitHub-authenticated metadata BEFORE capping or downloading any artifact.
    candidates = [
        run for run in runs
        if run.get("id") in plan_artifacts and is_candidate_run(run, ctx, allow_pr_on_main=allow_pr_on_main)
    ]
    candidates.sort(key=lambda run: _candidate_priority(run, tree_id, ctx))
    candidates = candidates[:max_candidates]

    plans = {}
    if candidates:
        with ThreadPoolExecutor(max_workers=min(8, len(candidates))) as pool:
            futures = {run["id"]: pool.submit(client.download_plan, plan_artifacts[run["id"]]) for run in candidates}
            for run_id, future in futures.items():
                plan = future.result()
                if plan is not None:
                    plans[run_id] = plan

    reused = {}
    adopted = {}
    adopted_runs = {}
    remaining_for_reuse = set(reusable_targets)
    required_reuse_artifacts = required_reuse_artifacts or {}

    for run in candidates:
        if not remaining_for_reuse:
            break
        run_id = run["id"]
        plan = plans.get(run_id)
        if not plan:
            continue
        # Plans include keys for *all* checks, even skipped ones. Avoid API calls to
        # validate an older PR and enumerate its jobs unless it ran a matching check.
        matching = [
            check for check in plan.get("run", [])
            if check in remaining_for_reuse and plan["keys"].get(check) == keys[check]
        ]
        if not matching:
            continue
        trusted = is_trusted_source(
            run, ctx, client, trusted_ci_blobs=trusted_ci_blobs, allow_pr_on_main=allow_pr_on_main,
        )
        adoptable = allow_inflight and is_adoptable_inflight(run, ctx)
        if not trusted and not adoptable:
            continue

        try:
            jobs_by_name = _job_map(client.list_run_jobs(run_id))
        except Exception:
            continue

        planner_ok = _planner_succeeded(jobs_by_name, planner_job_name)
        same_tree = bool(tree_id) and plan.get("tree_id") == tree_id
        on_main = is_main_branch_run(run, ctx)

        for check in matching:
            job_name = job_names.get(check, "")
            job = jobs_by_name.get(job_name)
            if trusted and job and job.get("status") == "completed" and job.get("conclusion") == "success":
                req_art = required_reuse_artifacts.get(check)
                if req_art and not _has_live_artifact(client, run_id, req_art):
                    continue
                reused[check] = {
                    "run_id": run_id,
                    "job_id": job.get("id"),
                    "job_name": job_name,
                    "url": job.get("html_url") or run.get("html_url", ""),
                    "source": "tree" if same_tree else "key",
                    "on_main": on_main,
                }
                adopted.pop(check, None)
                remaining_for_reuse.discard(check)
            elif adoptable and planner_ok and check not in adopted:
                if job and job.get("status") in ACTIVE_STATUSES:
                    adopted[check] = {
                        "run_id": run_id,
                        "job_name": job_name,
                        "url": job.get("html_url") or run.get("html_url", ""),
                    }
                    adopted_runs[run_id] = (run, plan, jobs_by_name)
                elif job is None and _pending_in_plan(
                    check, run, plan, jobs_by_name, job_names, need_app, planner_job_name,
                ):
                    adopted[check] = {
                        "run_id": run_id,
                        "job_name": job_name,
                        "url": run.get("html_url", ""),
                    }
                    adopted_runs[run_id] = (run, plan, jobs_by_name)

    # Guard against concurrency inversion and macOS runner starvation:
    # 1. If an older PR run is still building a stale `app` that we did NOT adopt, drop all adoptions from it.
    # 2. If an older PR run has any stale active/pending macOS job and we adopted ZERO macOS jobs from it,
    #    drop Linux-only adoptions from it so the obsolete run is cancelled immediately and frees macOS slots.
    if ctx.event == "pull_request":
        app_name = job_names.get("app", "")
        for run_id, (run, plan, jobs_by_name) in list(adopted_runs.items()):
            adopted_here = {c for c, info in adopted.items() if info["run_id"] == run_id}
            drop = False
            if app_name:
                app_job = jobs_by_name.get(app_name)
                stale_app_active = (
                    (app_job and app_job.get("status") in ACTIVE_STATUSES)
                    or (app_job is None and "app" in plan.get("run", []) and run.get("status") in ACTIVE_STATUSES)
                )
                if stale_app_active and "app" not in adopted_here:
                    drop = True
            if not drop and macos_checks and not (adopted_here & macos_checks):
                for mc in macos_checks:
                    mc_name = job_names.get(mc, "")
                    mc_job = jobs_by_name.get(mc_name)
                    mc_active = (
                        (mc_job and mc_job.get("status") in ACTIVE_STATUSES)
                        or (mc_job is None and mc in plan.get("run", []) and run.get("status") in ACTIVE_STATUSES)
                    )
                    if mc_active:
                        drop = True
                        break
            if drop:
                for check in adopted_here:
                    del adopted[check]

    run_now = [check for check in needed_list if check not in reused and check not in adopted]
    app_run_id = ""
    await_app = {}

    # If any downstream NEED_APP check executes here while `app` was reused or adopted, ensure
    # `Deck.app.tar.zst` is live and safe to consume (on `push` to `main`, never consume a non-main binary).
    downstream_running = any(check in need_app for check in run_now)
    if downstream_running and "app" not in run_now:
        if "app" in reused:
            source_run = reused["app"]["run_id"]
            binary_trusted = ctx.event == "pull_request" or reused["app"].get("on_main", False)
            if binary_trusted and _has_live_artifact(client, source_run, app_artifact_name):
                app_run_id = str(source_run)
            else:
                del reused["app"]
                run_now = [check for check in needed_list if check not in reused and check not in adopted]
        elif "app" in adopted:
            await_app = adopted["app"]
            app_run_id = str(adopted["app"]["run_id"])

    cancel_runs = []
    if ctx.event == "pull_request" and ctx.pr_number is not None:
        kept_run_ids = {info["run_id"] for info in adopted.values()}
        for run in runs:
            run_id = run.get("id")
            if not isinstance(run_id, int) or run_id == ctx.run_id or run_id in kept_run_ids:
                continue
            if run.get("status") not in ACTIVE_STATUSES:
                continue
            if ctx.run_number and run.get("run_number", 0) >= ctx.run_number:
                continue
            if is_same_pr(run, ctx):
                cancel_runs.append(run_id)

    return {
        "reused": reused,
        "adopted": adopted,
        "run": run_now,
        "app_run_id": app_run_id,
        "await_app": await_app,
        "cancel_runs": cancel_runs,
    }


def find_verified_passes(
    checks_to_verify,
    keys,
    job_names,
    *,
    repo,
    workflow_file,
    artifact_name,
    token,
    trusted_ci_blobs=None,
    client=None,
):
    """For release verification: find direct `success` runs on `main` or merged same-repo PRs verified against HEAD CI blobs."""
    if not token or not repo:
        return {}
    ctx = RunContext(
        repo=repo,
        workflow_file=workflow_file,
        artifact_name=artifact_name,
        event="push",
        run_id=0,
        run_number=0,
        head_repo=repo,
        token=token,
    )
    client = client or GitHubClient(repo, token)
    result = resolve_history(
        dict.fromkeys(checks_to_verify, "release"),
        keys,
        job_names,
        tree_id="",
        ctx=ctx,
        client=client,
        trusted_ci_blobs=trusted_ci_blobs,
        allow_pr_on_main=bool(trusted_ci_blobs),
        allow_inflight=False,
        max_candidates=50,
        runs_per_page=100,
        artifacts_per_page=100,
    )
    return result["reused"]
