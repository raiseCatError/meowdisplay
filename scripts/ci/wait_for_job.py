#!/usr/bin/env python3
"""Wait, inside a Tests job, for a step of another job of the same run to pass.

The Duo jobs use the products apple-builds uploads. duo-products, on Linux, calls
this so that no Mac is held while apple-builds waits for one of its own (#442).
Each Duo shard calls it again to learn which attempt's artifact to use:

  wait_for_job.py JOB STEP OUTPUT

It reads the run's jobs (filter=latest: the newest attempt of each job) until
STEP of JOB has passed, or JOB has completed. When STEP passed, it appends
`attempt=N` (the attempt that uploaded the artifact) to OUTPUT and exits 0,
without waiting for JOB's later steps. A re-run of only the failed jobs reuses
an earlier attempt's passed JOB, built from the same commit.

It fails closed (exit 1, OUTPUT untouched) when STEP failed or was skipped,
JOB ended without STEP passing (failed, cancelled, skipped), JOB never
appeared or disappeared, nothing finished within the time limit, or the API kept
failing. It never reports success it didn't see.

Reads GH_TOKEN, GITHUB_REPOSITORY, GITHUB_RUN_ID and GITHUB_API_URL, and
optionally WAIT_TIMEOUT_SECONDS (default 2400), WAIT_INTERVAL_SECONDS (default
15) and WAIT_QUEUE_SECONDS. With WAIT_QUEUE_SECONDS, JOB may wait that long for a
runner, and the time limit counts from when it has one; without it the time limit
covers both.
"""
from __future__ import annotations

import json
import os
import re
import sys
import time
import urllib.request
from typing import Callable, Optional

# How long a job may be absent from the run before that counts as not being part of it:
# jobs that need the same job as this one are created together, but not atomically, and a
# listing can leave out a job that an earlier one had (#442).
MISSING_GRACE_SECONDS = 180
# The states of a job that has no runner yet.
QUEUED = ("queued", "waiting", "pending", "requested")
# Consecutive API failures tolerated (transient 5xx and timeouts) before giving up.
MAX_API_ERRORS = 8


def find(jobs: list[dict], name: str) -> Optional[dict]:
    """The newest attempt of the job called `name`, if the run has one."""
    matches = [j for j in jobs if j.get("name") == name]
    return max(matches, key=lambda j: j.get("run_attempt", 0)) if matches else None


def completed_upload(job: dict, step: str) -> Optional[tuple[str, int]]:
    """Read the producing attempt from the step label recorded at upload time.

    GitHub copies successful jobs into a partial rerun with the new run_attempt,
    retaining the executed step labels and the original artifact.
    """
    pattern = rf"{re.escape(step)} \(attempt ([1-9][0-9]*)\)"
    for entry in job.get("steps") or []:
        match = re.fullmatch(pattern, entry.get("name", ""))
        if match and entry.get("status") == "completed":
            attempt = int(match[1])
            latest = job.get("run_attempt")
            if not isinstance(latest, int) or attempt > latest:
                return "inconsistent upload and job attempts", attempt
            return entry.get("conclusion") or "unknown", attempt
    return None


def wait(name: str, step: str, list_jobs: Callable[[], list], *, timeout: float, interval: float,
         queue_timeout: Optional[float] = None, clock: Callable[[], float] = time.monotonic, sleep: Callable[[float], None] = time.sleep,
         log: Callable[[str], None] = print) -> tuple[bool, str, Optional[int]]:
    """(passed, why, attempt). list_jobs() returns the run's latest jobs or raises."""
    start = last_seen = clock()
    started = None if queue_timeout is not None else start  # what the time limit counts from
    errors = 0
    last_state = None
    while True:
        elapsed = clock() - start
        try:
            job = find(list_jobs(), name)
            errors = 0
        except Exception as error:  # noqa: BLE001 - any failure to read is retried, then fails
            errors += 1
            if errors >= MAX_API_ERRORS:
                return False, f"the run's jobs could not be read ({errors} times): {error}", None
            job = None
            log(f"reading the run's jobs failed ({error}); retrying")
        else:
            if job is None:
                if clock() - last_seen >= MISSING_GRACE_SECONDS:
                    return False, f"{name} is not part of this run", None
            elif (upload := completed_upload(job, step)) is not None or job.get("status") == "completed":
                done, attempt = upload if upload is not None else (None, None)
                if done != "success":
                    why = (f"{name}'s step \"{step}\" is {done}" if done is not None
                           else f"{name} is {job.get('conclusion')} without its step \"{step}\" passing")
                    return False, why, None
                return True, f"{name}'s step \"{step}\" passed (attempt {attempt}) after {int(elapsed)} s", attempt
            else:
                state, last_seen = job.get("status"), clock()
                if state not in QUEUED and started is None:
                    started = last_seen
                if state != last_state:
                    log(f"{name} is {state}; waiting ({int(elapsed)} s so far)")
                    last_state = state
        if started is None:
            if elapsed >= queue_timeout:
                return False, f"{name} got no runner within {int(queue_timeout)} s", None
        elif clock() - started >= timeout:
            return False, f"{name} did not finish within {int(timeout)} s", None
        sleep(interval)


def github_jobs() -> list:
    base = os.environ.get("GITHUB_API_URL", "https://api.github.com")
    path = (f"/repos/{os.environ['GITHUB_REPOSITORY']}/actions/runs/{int(os.environ['GITHUB_RUN_ID'])}"
            "/jobs?filter=latest&per_page=100")
    request = urllib.request.Request(base + path, headers={
        "Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28",
        "Authorization": f"Bearer {os.environ['GH_TOKEN']}"})
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)["jobs"]


def main(argv: list[str]) -> int:
    if len(argv) != 4:
        print(__doc__, file=sys.stderr)
        return 2
    name, step, output = argv[1], argv[2], argv[3]
    try:
        passed, why, attempt = wait(
            name, step, github_jobs,
            timeout=float(os.environ.get("WAIT_TIMEOUT_SECONDS", "2400")),
            interval=float(os.environ.get("WAIT_INTERVAL_SECONDS", "15")),
            queue_timeout=float(queue) if (queue := os.environ.get("WAIT_QUEUE_SECONDS")) else None)
    except Exception as error:  # noqa: BLE001 - a broken wait is a failed wait
        passed, why, attempt = False, f"the wait could not run: {error}", None
    if not passed:
        print(f"::error::{why}")
        return 1
    with open(output, "a", encoding="utf-8") as out:
        out.write(f"attempt={attempt}\n")
    print(why)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
