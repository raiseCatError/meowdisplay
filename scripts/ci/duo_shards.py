#!/usr/bin/env python3
"""The iPhone Duo UI tests in two shards, and the `ios-duo` verdict over them.

Two suites (.engineering/2.3/DUO-TEST-AUDIT.md on mission/2.3 has the audit):
  - the platform suite, on a push to dev (the integration gate): PLATFORM_SUITE,
    one test for each seam only a simulator can check, all in the first shard.
    Its `classes` output is PLATFORM_MARK, never the class list, so the
    promotion gate (which requires the complete suite) can't take it for one.
  - the complete suite everywhere else: every test of the selected classes.
    A push to dev whose changes job failed or fell back to full CI runs it
    too (never narrower when unsure), and so does every push to dev after a
    complete-suite failure there, until the complete suite passes again
    (DUO_COMPLETE_OWED, from dev_anchors.py).

The complete suite runs about 28 minutes on one hosted Duo, so it is split over two
`duo-tests` jobs, each with its own simulator. SHARD_TWO names the slowest
tests; the second shard runs those of them in the selected classes, the first
runs every other test method of the selected classes, read from iOSUITests/.
A new test therefore lands in the first shard by default and is never left
out. Each shard names its methods one by one (-only-testing has precedence
over -skip-testing in xcodebuild, so a class with exclusions is not an
option), and each named method must have passed or skipped.

  duo_shards.py plan SHARD OUTPUT
      The classes (ui test selection, as ios-duo always chose them) and, for
      SHARD 1 or 2, its xcodebuild arguments and what must have passed.
      SHARD 0 writes the classes only. Reads CHANGES, FULL, DUO_COMPLETE_OWED, EVENT, REF, BASE,
      SELECTED.

  duo_shards.py verify OUTPUT
      For the `ios-duo` job: every shard of this run passed, and each shard
      with tests ran them (its UI test step succeeded) on the simulator
      products of apple-builds' latest attempt: the step's name carries the
      attempt it downloaded. A re-run that rebuilt the products can't keep a
      pass for older ones. A listing where one of those jobs is missing or not
      finished is read again for up to SETTLE_SECONDS: ios-duo runs after all
      of them, so it is behind (#442). Writes products_attempt (apple-builds' attempt) to
      OUTPUT. Reads CHANGES, FULL, EVENT, REF, BASE, SELECTED (for each shard's plan),
      GH_TOKEN, GITHUB_REPOSITORY, GITHUB_RUN_ID and GITHUB_API_URL.

Both fail closed (exit 1, OUTPUT untouched) on anything they can't establish.
"""
from __future__ import annotations

import json
import os
import re
import sys
import time
import urllib.request
from pathlib import Path
from typing import Callable

# Isolated (-I) CI invocations still need the modules next to this script.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import ui_selection
import wait_for_job

TARGET = "OpenSidecariOSUITests"
SHARDS = (1, 2)
SHARD_JOB = "duo-tests"
BUILDS_JOB = "apple-builds"
# The shard's test step; tests.yml appends " (products of attempt N)", N the apple-builds
# attempt whose products it downloaded.
TEST_STEP = "UI tests on iPhone Duo"
TEST_STEP_NAME = re.compile(re.escape(TEST_STEP) + r" \(products of attempt (\d*)\)")
TEST_DIR = Path(__file__).resolve().parents[2] / "iOSUITests"
TOP_LEVEL = re.compile(r"^(?:(?:final|public|internal)\s+)*(?:class|extension|struct|enum)\s+(\w+)")
# Attributes may take arguments (`@available(iOS 16.4, *) func testX()`): a method the parser
# missed would be in neither shard's arguments nor its expected tests.
TEST_METHOD = re.compile(r"^\s+(?:@\w+(?:\([^)]*\))?\s+)*(?:(?:override|public|internal|open|final)\s+)*"
                         r"func (test\w*)\(\)")
# The second shard: Class/test, with its seconds on the hosted Duo (run 47511597459). Run 1
# measured these at 921 s and the rest at 926 s; the first shard runs the rest.
SHARD_TWO = (
    "AdaptiveLayoutTests/testReceiverChromeFramesStayStableInPortrait",        # 188
    "AdaptiveLayoutTests/testReceiverChromeFramesStayStableInLandscapeLeft",   # 91 (failed), 170 in run 3
    "AdaptiveLayoutTests/testReceiverChromeFramesStayStableInLandscapeRight",  # 221
    "AdaptiveLayoutTests/testAppMenuBarCanCollapseAndFollowsControlInactivity",  # 93
    "DemoModeSmokeTests/testExploreDemoSettingsAndExit",                      # 123
    "DemoModeSmokeTests/testExploreDemoSettingsAndExitLandscape",             # 119
    "DemoModeSmokeTests/testWindowSwitcherDefaultsToStagePeekAndRailPersists",  # 86
)
# The platform suite: one test per seam that needs UIKit, SwiftUI or the scene on the Duo
# (seconds in run 47550087870). The host tests cover the logic behind each on every PR.
PLATFORM_SUITE = (
    "DemoModeSmokeTests/testExploreDemoSettingsAndExit",                              # 148 navigation
    "AdaptiveLayoutTests/testReceiverChromeFramesStayStableInPortrait",               # 149 composition, rails
    "AdaptiveLayoutTests/testAppMenuBarCanCollapseAndFollowsControlInactivity",       # 98 one-touch reveal
    "AdaptiveLayoutTests/testNaturalTouchClicksWithForegroundRailsAndTrackpadTab",    # 52 touch delivery
    "AdaptiveLayoutTests/testControlsStayInsideTheWindowThroughEveryOrientationIncludingUpsideDown",  # 58
    "AdaptiveLayoutTests/testControlsKeepOffAVerticalFoldInEveryLayout",              # 26 reserved regions
    "AdaptiveLayoutTests/testOverviewSelectionZoomPanFitAllAndTapTargeting",          # 30 gestures
)
# The only tests that may skip on the hosted Duo, each with why. A skip is not evidence that
# a behavior works: any other skip fails its shard, and no platform-suite test may skip.
# Seen in run 47611626320 (2026-12-06): exactly these five skipped in the complete suite.
LIVE_MAC = "needs a live paired Mac; CI has none (MEOW_NO_LIVE_MAC=1 skips at once)"
ALLOWED_SKIPS = {
    "DemoModeSmokeTests/testConnectsToThePairedMac": LIVE_MAC,
    "DemoModeSmokeTests/testRotatesAPaneOnTheLiveMac": LIVE_MAC,
    "DemoModeSmokeTests/testStagePeekOnALiveMac": LIVE_MAC,
    "DemoModeSmokeTests/testTwistTurnsAPaneAndTheTrackpadCursorShowsOnTheLiveMac": LIVE_MAC,
    # Coverage gap, recorded in DUO-TEST-AUDIT.md: phones start in Trackpad mode and the test never
    # changes a device's Input Mode, so the Touch Style screen never runs in CI. The stored
    # default is host-tested (InputDefaultsTests).
    "DemoModeSmokeTests/testTouchStyleShowsSmartTouchForClassicAndIsRemembered":
        "Input Mode is Trackpad on a phone; the test leaves it as it is",
}
# How long, and how often, `verify` reads the run's jobs again while a needed one still looks
# missing or unfinished.
SETTLE_SECONDS = 120
SETTLE_INTERVAL_SECONDS = 10
PLATFORM_REF = "refs/heads/dev"
PLATFORM_MARK = "platform-suite"


def ci_classes() -> tuple[str, ...]:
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


def is_platform(changes: str, full: str, event: str, ref: str, owed: str) -> bool:
    """The platform suite runs on a push to dev whose changes job succeeded and chose the jobs
    itself (full "false", never empty: an older changes job or a fallback to full CI is unsure),
    and only while no complete-suite failure on dev is outstanding (owed "false", never empty:
    dev_anchors.py could not tell). A platform pass can't clear a complete failure."""
    return (changes == "success" and full == "false" and owed == "false"
            and event == "push" and ref == PLATFORM_REF)


def test_methods(sources: dict[str, str]) -> list[str]:
    """Every "Class/testMethod" XCTest runs from these Swift sources: each non-private
    `func test...()` belongs to the top-level class or extension it follows."""
    found: list[str] = []
    for name in sorted(sources):
        owner = None
        for line in sources[name].splitlines():
            top = TOP_LEVEL.match(line)
            if top:
                owner = top.group(1)
            method = TEST_METHOD.match(line)
            if method and owner and not re.search(r"\b(private|fileprivate|static|class)\s+func\b", line):
                found.append(f"{owner}/{method.group(1)}")
    return found


def read_sources(directory: Path = TEST_DIR) -> dict[str, str]:
    sources = {path.name: path.read_text(encoding="utf-8") for path in directory.glob("*.swift")}
    if not sources:
        raise RuntimeError(f"no UI test sources in {directory}")
    return sources


def plan(shard: int, chosen: list[str], methods: list[str], platform: bool = False) -> dict[str, str]:
    """xcodebuild's -only-testing arguments for SHARD (one per test method) and what must pass:
    expect_classes (each ran a passing test), expect_tests (each passed) and may_skip (the
    tests of this shard that may skip instead, from ALLOWED_SKIPS; never a platform test)."""
    if shard not in SHARDS:
        raise ValueError(f"no shard {shard}")
    if platform:
        # A renamed or deleted platform test must fail the plan, never shrink the suite.
        missing = [t for t in PLATFORM_SUITE if t not in methods]
        if missing:
            raise ValueError(f"platform suite tests not found in iOSUITests/: {' '.join(missing)}")
        tests = list(PLATFORM_SUITE) if shard == 1 else []
        chosen = [c for c in chosen if any(t.startswith(c + "/") for t in PLATFORM_SUITE)]
    else:
        selected = [m for m in methods if m.split("/")[0] in chosen]
        if shard == 1:
            tests = [m for m in selected if m not in SHARD_TWO]
        else:
            tests = [m for m in selected if m in SHARD_TWO]
    classes_run = [c for c in chosen if any(t.startswith(c + "/") for t in tests)]
    may_skip = [] if platform else [t for t in tests if t in ALLOWED_SKIPS]
    return {"args": " ".join(f"-only-testing:{TARGET}/{t}" for t in tests),
            "expect_classes": " ".join(classes_run), "expect_tests": " ".join(tests),
            "may_skip": " ".join(may_skip), "empty": "false" if tests else "true"}


def unsettled(jobs: list[dict]) -> bool:
    """True when a job ios-duo needs is missing or not finished in this listing, and none of them
    ended in anything but success (that decides at once)."""
    needed = {name: wait_for_job.find(jobs, name)
              for name in (BUILDS_JOB, *(f"{SHARD_JOB} ({s})" for s in SHARDS))}
    finished = [j for j in needed.values() if j and j.get("status") == "completed"]
    return len(finished) < len(needed) and all(j.get("conclusion") == "success" for j in finished)


def settled_verdict(list_jobs: Callable[[], list[dict]], plans: dict[int, dict[str, str]], *,
                    clock: Callable[[], float] = time.monotonic) -> tuple[bool, str, int | None]:
    """`verdict`, from a listing that has caught up. After SETTLE_SECONDS the last one decides."""
    start = clock()
    while True:
        jobs = list_jobs()
        result = verdict(jobs, plans)
        if result[0] or not unsettled(jobs) or clock() - start >= SETTLE_SECONDS:
            return result
        print(f"the run's job list is behind ({result[1]}); reading it again")
        sleep(SETTLE_INTERVAL_SECONDS)


def verdict(jobs: list[dict], plans: dict[int, dict[str, str]]) -> tuple[bool, str, int | None]:
    """(passed, why, apple-builds' attempt) from the run's latest jobs and each shard's plan."""
    producer = wait_for_job.find(jobs, BUILDS_JOB)
    if producer is None:
        return False, f"{BUILDS_JOB} is missing", None
    upload = wait_for_job.completed_upload(producer, "Upload the simulator products")
    if upload is None or upload[0] != "success":
        return False, f"{BUILDS_JOB} has no verified simulator upload", None
    built = upload[1]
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
            continue
        steps = [s for s in job.get("steps") or [] if str(s.get("name", "")).startswith(TEST_STEP)]
        if plans[shard]["empty"] == "true":
            if any(s.get("conclusion") != "skipped" for s in steps):
                problems.append(f"{name} ran tests where its plan has none")
            continue
        if len(steps) != 1:
            problems.append(f"{name} has {len(steps)} test steps, not one")
            continue
        named = TEST_STEP_NAME.fullmatch(str(steps[0].get("name", "")))
        if steps[0].get("conclusion") != "success" or not named:
            problems.append(f"{name}'s tests are {steps[0].get('conclusion')} ({steps[0].get('name')})")
        elif named.group(1) != str(built):
            problems.append(f"{name} tested the products of attempt {named.group(1) or 'none'}, not "
                            f"{BUILDS_JOB} attempt {built}'s: re-run it")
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
        path = f"/repos/{repository}/actions/runs/{run_id}/jobs?filter=latest&per_page=100&page={page}"
        for attempt in range(4):  # transient API failures
            try:
                batch = api(path)["jobs"]
                break
            except Exception:
                if attempt == 3:
                    raise
                sleep(5 * (attempt + 1))
        jobs.extend(batch)
        if len(batch) < 100:
            return jobs
    raise RuntimeError("too many jobs")


def sleep(seconds: float) -> None:
    time.sleep(seconds)


def github_api(path: str) -> dict:
    base = os.environ.get("GITHUB_API_URL", "https://api.github.com")
    request = urllib.request.Request(base + path, headers={
        "Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28",
        "Authorization": f"Bearer {os.environ['GH_TOKEN']}"})
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def main(argv: list[str], api: Callable[[str], dict] = github_api) -> int:
    try:
        chosen = classes(os.environ.get("CHANGES", ""), os.environ.get("EVENT", ""),
                         os.environ.get("BASE", ""), os.environ.get("SELECTED", ""), ci_classes())
        platform = is_platform(os.environ.get("CHANGES", ""), os.environ.get("FULL", ""),
                               os.environ.get("EVENT", ""), os.environ.get("REF", ""),
                               os.environ.get("DUO_COMPLETE_OWED", ""))
        if len(argv) == 4 and argv[1] == "plan":
            shard = int(argv[2])
            lines = {"classes": PLATFORM_MARK if platform else " ".join(chosen)}
            if shard:
                lines.update(plan(shard, chosen, test_methods(read_sources()), platform))
            output = argv[3]
            message = f"Duo UI test classes: {lines['classes']}" + (f"; shard {shard}: {lines['args'] or 'nothing'}"
                                                                    if shard else "")
        elif len(argv) == 3 and argv[1] == "verify":
            methods = test_methods(read_sources())
            plans = {s: plan(s, chosen, methods, platform) for s in SHARDS}
            passed, why, built = settled_verdict(lambda: run_jobs(api), plans)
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
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
            summary.write(message + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
