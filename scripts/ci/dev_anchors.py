#!/usr/bin/env python3
"""List, for each Tests job, the dev commits on which that job last passed.

Used by the `changes` job in .github/workflows/tests.yml for pushes to dev,
which runs the copy of this file from dev before the push. It writes a JSON
object to OUTPUT: job key (classify_pr_paths.JOBS) -> up to five commit SHAs,
newest first, of earlier Tests runs for pushes to dev in which that job
passed. classify_pr_paths.py --anchors then picks, per job, the newest of
them that is an ancestor of the pushed commit, and runs the job only if
something it needs changed since. It never decides anything itself.

Only completed jobs that passed count: a job that was skipped, failed,
cancelled or is still running is no evidence. `mac` counts where mac-tests
passed and apple-builds' macOS receiver build step passed; the iOS build
(ios_build) where apple-builds' two iOS steps passed. The `mac` job itself
only judges those two, so it proves nothing (and runs from before the split,
whose `mac` job did the work, give no anchors: their jobs run once more).
Runs from another repository or another workflow file never count. Any API error exits
non-zero without writing OUTPUT, and tests.yml then runs full CI.

With a second argument it also writes OWED: "true" or "false", whether the
complete Duo suite is owed. A platform-suite pass is weaker evidence than the
complete suite: once the complete suite failed on dev, only a later complete
pass clears that, so until then ios-duo runs the complete suite on every dev
push (duo_shards.py reads it as DUO_COMPLETE_OWED). The suite a run used is in
the name of ios-duo's verify step (DUO_VERIFY_STEP). A failed ios-duo whose
suite can't be read counts as a complete failure.

Usage: dev_anchors.py OUTPUT [OWED]   (reads GH_TOKEN, GITHUB_REPOSITORY,
                                       GITHUB_RUN_ID and GITHUB_API_URL)
"""
from __future__ import annotations

import json
import os
import sys
import urllib.request
from typing import Callable, Iterable

WORKFLOW = ".github/workflows/tests.yml"
# Job name in tests.yml -> the classifier keys it proves on its own.
JOB_KEYS = {
    "ios-duo": ("ios_ui",),
    "android": ("android",),
    "release-tooling": ("release_tooling",),
    "press-kit": ("press_kit",),
    "tailnet-apps": ("tailnet",),
}
# mac is the macOS tests job and a step of the builds job; ios_build is two steps of the
# builds job. Every listed step must have passed, in a builds job that passed.
MAC_TESTS_JOB = "mac-tests"
BUILDS_JOB = "apple-builds"
MAC_BUILD_STEPS = ("Build macOS receiver app",)
IOS_BUILD_STEPS = ("Build iOS receiver app", "Check reserved-region SDK gate")
# ios-duo's verify step: "<DUO_VERIFY_STEP> (complete suite)" or "(platform suite)".
DUO_JOB = "ios-duo"
DUO_VERIFY_STEP = "Every shard tested this run's products"
KEYS = ("mac", "ios_build", "ios_ui", "android", "release_tooling", "press_kit", "tailnet")
PER_KEY = 5
RUNS = 30


def passed(job: dict | None) -> bool:
    return bool(job) and job.get("status") == "completed" and job.get("conclusion") == "success"


def steps_passed(job: dict | None, names: tuple[str, ...]) -> bool:
    if not passed(job):
        return False
    steps = {step.get("name"): step.get("conclusion") for step in job.get("steps") or []}
    return all(steps.get(name) == "success" for name in names)


def proves(jobs: list[dict]) -> tuple[str, ...]:
    """The classifier keys one run's finished jobs prove passed."""
    by_name = {job.get("name"): job for job in jobs}
    keys: list[str] = []
    for job in jobs:
        if passed(job):
            keys.extend(JOB_KEYS.get(job.get("name", ""), ()))
    builds = by_name.get(BUILDS_JOB)
    if passed(by_name.get(MAC_TESTS_JOB)) and steps_passed(builds, MAC_BUILD_STEPS):
        keys.append("mac")
    if steps_passed(builds, IOS_BUILD_STEPS):
        keys.append("ios_build")
    return tuple(keys)


def dev_runs(runs: Iterable[dict], repository: str, current_run: int) -> Iterable[dict]:
    """The earlier Tests runs for pushes to dev in this repository, newest first."""
    for run in runs:
        if run.get("id") == current_run:
            continue
        if run.get("event") != "push" or run.get("head_branch") != "dev" or run.get("path") != WORKFLOW:
            continue
        if (run.get("repository") or {}).get("full_name") != repository:
            continue
        if (run.get("head_repository") or {}).get("full_name") != repository:
            continue
        yield run


def duo_suite(job: dict) -> str | None:
    """"complete" or "platform", from ios-duo's verify step name; None if it isn't there."""
    for step in job.get("steps") or []:
        name = step.get("name") or ""
        if name == f"{DUO_VERIFY_STEP} (complete suite)":
            return "complete"
        if name == f"{DUO_VERIFY_STEP} (platform suite)":
            return "platform"
    return None


def complete_owed(runs: Iterable[dict], jobs_of: Callable[[dict], list], repository: str,
                  current_run: int) -> bool:
    """True when the newest finished ios-duo that says anything about the complete suite
    failed: a complete pass clears it, a platform pass or failure says nothing about it, and
    a failure whose suite is unknown counts as complete (fail closed). Skipped, cancelled and
    unfinished jobs are no evidence."""
    for run in dev_runs(runs, repository, current_run):
        job = next((j for j in jobs_of(run) if j.get("name") == DUO_JOB), None)
        if not job or job.get("status") != "completed":
            continue
        suite = duo_suite(job)
        if job.get("conclusion") == "success" and suite == "complete":
            return False
        if job.get("conclusion") == "failure" and suite != "platform":
            return True
    return False


def anchors_from(runs: Iterable[dict], jobs_of: Callable[[dict], list], repository: str,
                 current_run: int) -> dict[str, list[str]]:
    """runs: newest first, as the API lists them. jobs_of(run) -> that run's latest jobs."""
    found: dict[str, list[str]] = {key: [] for key in KEYS}
    for run in dev_runs(runs, repository, current_run):
        sha = run.get("head_sha", "")
        for key in proves(jobs_of(run)):
            if sha not in found[key] and len(found[key]) < PER_KEY:
                found[key].append(sha)
        if all(len(shas) >= PER_KEY for shas in found.values()):
            break
    return found


def api(path: str) -> dict:
    base = os.environ.get("GITHUB_API_URL", "https://api.github.com")
    request = urllib.request.Request(base + path, headers={
        "Authorization": f"Bearer {os.environ['GH_TOKEN']}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
    })
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def main(argv: list[str]) -> int:
    if len(argv) not in (2, 3):
        print(__doc__, file=sys.stderr)
        return 2
    repository = os.environ["GITHUB_REPOSITORY"]
    current_run = int(os.environ["GITHUB_RUN_ID"])
    runs = api(f"/repos/{repository}/actions/workflows/tests.yml/runs"
               f"?branch=dev&event=push&per_page={RUNS}")["workflow_runs"]

    jobs: dict[int, list] = {}

    def jobs_of(run: dict) -> list:
        run_id = int(run["id"])
        if run_id not in jobs:
            jobs[run_id] = api(f"/repos/{repository}/actions/runs/{run_id}/jobs?filter=latest&per_page=100")["jobs"]
        return jobs[run_id]

    found = anchors_from(runs, jobs_of, repository, current_run)
    owed = complete_owed(runs, jobs_of, repository, current_run) if len(argv) == 3 else None
    with open(argv[1], "w", encoding="utf-8") as out:
        json.dump(found, out)
    if owed is not None:
        with open(argv[2], "w", encoding="utf-8") as out:
            out.write("true" if owed else "false")
        print(f"complete Duo suite owed: {'yes' if owed else 'no'}")
    for key, shas in found.items():
        print(f"{key}: {', '.join(sha[:12] for sha in shas) or 'none'}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
