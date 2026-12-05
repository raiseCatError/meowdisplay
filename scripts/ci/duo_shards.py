#!/usr/bin/env python3
"""The iPhone Duo UI tests in two shards, and the `ios-duo` verdict over them.

The suite runs about 28 minutes on one hosted Duo, so it is split over two
`duo-tests` jobs, each with its own simulator. SHARD_TWO names the slowest
tests; the second shard runs those of them in the selected classes, the first
runs everything else in the selected classes. A new test therefore lands in
the first shard by default and is never left out.

  duo_shards.py plan SHARD OUTPUT
      The classes (ui test selection, as ios-duo always chose them) and, for
      SHARD 1 or 2, its xcodebuild arguments and what must have passed.
      SHARD 0 writes the classes only. Reads CHANGES, EVENT, BASE, SELECTED.

  duo_shards.py verify OUTPUT
      For the `ios-duo` job: every shard of this run passed, each on the
      simulator products of apple-builds' latest attempt or a later one, so a
      re-run that rebuilt the products can't keep a pass for older ones. Writes
      products_attempt (apple-builds' attempt) to OUTPUT. Reads GH_TOKEN,
      GITHUB_REPOSITORY, GITHUB_RUN_ID and GITHUB_API_URL.

Both fail closed (exit 1, OUTPUT untouched) on anything they can't establish.
"""
from __future__ import annotations

import json
import os
import sys
import urllib.request
from pathlib import Path
from typing import Callable

TARGET = "OpenSidecariOSUITests"
SHARDS = (1, 2)
SHARD_JOB = "duo-tests"
BUILDS_JOB = "apple-builds"
# The second shard: Class/test, with its seconds on the hosted Duo (run 47511597459). About
# half of the suite's 1,850 s; the first shard runs the rest.
SHARD_TWO = (
    "AdaptiveLayoutTests/testReceiverChromeFramesStayStableInPortrait",        # 188
    "AdaptiveLayoutTests/testReceiverChromeFramesStayStableInLandscapeLeft",   # 205
    "AdaptiveLayoutTests/testReceiverChromeFramesStayStableInLandscapeRight",  # 221
    "AdaptiveLayoutTests/testAppMenuBarCanCollapseAndFollowsControlInactivity",  # 93
    "DemoModeSmokeTests/testExploreDemoSettingsAndExit",                      # 123
    "DemoModeSmokeTests/testExploreDemoSettingsAndExitLandscape",             # 119
)


def ci_classes() -> tuple[str, ...]:
    here = str(Path(__file__).resolve().parent)
    if here not in sys.path:
        sys.path.insert(0, here)
    import ui_selection
    return ui_selection.CI_CLASSES


def classes(changes: str, event: str, base: str, selected: str, all_classes: tuple[str, ...]) -> list[str]:
    """Every class, except on a pull request into dev or a feature branch whose selection names
    known classes: never narrower on the dev gate, on a pull request into or a push to main or
    release/*, on a manual run, or when the changes job failed."""
    chosen = list(all_classes)
    narrowing = (changes == "success" and event == "pull_request" and base != "main"
                 and not base.startswith("release/") and selected.split())
    if narrowing and all(c in all_classes for c in selected.split()):
        chosen = selected.split()
    return chosen


def plan(shard: int, chosen: list[str]) -> dict[str, str]:
    """xcodebuild's -only-testing/-skip-testing arguments for SHARD, and what must pass:
    expect_classes (each ran a passing test) and expect_tests (each passed)."""
    heavy = [t for t in SHARD_TWO if t.split("/")[0] in chosen]
    if shard == 1:
        only = [f"-only-testing:{TARGET}/{c}" for c in chosen]
        only += [f"-skip-testing:{TARGET}/{t}" for t in heavy]
        expect_classes, expect_tests = chosen, []
    elif shard == 2:
        only = [f"-only-testing:{TARGET}/{t}" for t in heavy]
        expect_classes, expect_tests = [], heavy
    else:
        raise ValueError(f"no shard {shard}")
    return {"args": " ".join(only), "expect_classes": " ".join(expect_classes),
            "expect_tests": " ".join(expect_tests), "empty": "true" if not (expect_classes or expect_tests) else "false"}


def verdict(jobs: list[dict]) -> tuple[bool, str, int | None]:
    """(passed, why, apple-builds' attempt) from the run's latest jobs."""
    builds = [j for j in jobs if j.get("name") == BUILDS_JOB]
    if not builds:
        return False, f"{BUILDS_JOB} is missing", None
    built = max(j.get("run_attempt") or 0 for j in builds)
    if built < 1:
        return False, f"{BUILDS_JOB} has no attempt number", None
    problems = []
    for shard in SHARDS:
        name = f"{SHARD_JOB} ({shard})"
        matches = [j for j in jobs if j.get("name") == name]
        if not matches:
            problems.append(f"{name} is missing")
            continue
        job = max(matches, key=lambda j: j.get("run_attempt") or 0)
        if job.get("status") != "completed" or job.get("conclusion") != "success":
            problems.append(f"{name} is {job.get('conclusion') or job.get('status')}")
        elif (job.get("run_attempt") or 0) < built:
            problems.append(f"{name} (attempt {job.get('run_attempt')}) tested older products than "
                            f"{BUILDS_JOB} attempt {built}: re-run it")
    extra = sorted({j.get("name") for j in jobs if str(j.get("name", "")).startswith(SHARD_JOB + " (")}
                   - {f"{SHARD_JOB} ({s})" for s in SHARDS})
    if extra:
        problems.append(f"unexpected shards {extra}")
    if problems:
        return False, "; ".join(problems), None
    return True, f"every shard passed on {BUILDS_JOB} attempt {built}'s products", built


def run_jobs(api: Callable[[str], dict]) -> list[dict]:
    repository, run_id = os.environ["GITHUB_REPOSITORY"], int(os.environ["GITHUB_RUN_ID"])
    jobs: list[dict] = []
    for page in range(1, 11):
        batch = api(f"/repos/{repository}/actions/runs/{run_id}/jobs?filter=latest&per_page=100&page={page}")["jobs"]
        jobs.extend(batch)
        if len(batch) < 100:
            return jobs
    raise RuntimeError("too many jobs")


def github_api(path: str) -> dict:
    base = os.environ.get("GITHUB_API_URL", "https://api.github.com")
    request = urllib.request.Request(base + path, headers={
        "Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28",
        "Authorization": f"Bearer {os.environ['GH_TOKEN']}"})
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def main(argv: list[str], api: Callable[[str], dict] = github_api) -> int:
    try:
        if len(argv) == 4 and argv[1] == "plan":
            shard = int(argv[2])
            chosen = classes(os.environ.get("CHANGES", ""), os.environ.get("EVENT", ""),
                             os.environ.get("BASE", ""), os.environ.get("SELECTED", ""), ci_classes())
            lines = {"classes": " ".join(chosen)}
            if shard:
                lines.update(plan(shard, chosen))
            output = argv[3]
            message = f"Duo UI test classes: {lines['classes']}" + (f"; shard {shard}: {lines['args'] or 'nothing'}"
                                                                    if shard else "")
        elif len(argv) == 3 and argv[1] == "verify":
            passed, why, built = verdict(run_jobs(api))
            if not passed:
                print(f"::error::ios-duo: {why}")
                return 1
            lines, output, message = {"products_attempt": str(built)}, argv[2], f"ios-duo: {why}"
        else:
            print(__doc__, file=sys.stderr)
            return 2
    except Exception as error:  # anything not established is a failure
        print(f"::error::duo_shards.py could not decide: {error}")
        return 1
    with open(output, "a", encoding="utf-8") as handle:
        for key, value in lines.items():
            handle.write(f"{key}={value}\n")
    print(message)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
