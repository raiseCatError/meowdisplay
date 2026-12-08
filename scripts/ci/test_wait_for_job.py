#!/usr/bin/env python3
"""wait_for_job.py: ios-duo waits for apple-builds, and fails closed."""
from __future__ import annotations

import os
import re
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import wait_for_job  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]


STEP = "Upload the simulator products"
UPLOAD_LABEL = STEP + " (attempt ${{ github.run_attempt }})"


def job(status="completed", conclusion="success", attempt=1, name="apple-builds", steps=None):
    if steps is None:
        # A finished job's upload step ended as the job did (skipped, here, when the job was).
        steps = [] if status != "completed" else [step(conclusion or "unknown", attempt=attempt)]
    return {"name": name, "status": status, "conclusion": conclusion, "run_attempt": attempt, "steps": steps}


def step(conclusion="success", status="completed", name=None, attempt=1):
    if name is None:
        name = f"{STEP} (attempt {attempt})"
    return {"name": name, "status": status, "conclusion": conclusion if status == "completed" else None}


class FakeRun:
    """Answers list_jobs() from a script of responses, one per poll, on a fake clock."""

    def __init__(self, responses):
        self.responses = list(responses)
        self.now = 0.0
        self.polls = 0

    def list_jobs(self):
        self.polls += 1
        response = self.responses.pop(0) if len(self.responses) > 1 else self.responses[0]
        if isinstance(response, Exception):
            raise response
        return response

    def sleep(self, seconds):
        self.now += seconds

    def wait(self, timeout=600, interval=15):
        return wait_for_job.wait("apple-builds", STEP, self.list_jobs, timeout=timeout, interval=interval,
                                 clock=lambda: self.now, sleep=self.sleep, log=lambda _: None)


class Wait(unittest.TestCase):
    def test_waits_through_queued_and_in_progress_then_passes(self):
        run = FakeRun([[job("queued", None)], [job("in_progress", None)], [job("in_progress", None)],
                       [job(), job("in_progress", None, name="mac-tests")]])
        passed, _, attempt = run.wait()
        self.assertTrue(passed)
        self.assertEqual(attempt, 1)
        self.assertEqual(run.polls, 4)

    def test_passes_once_the_step_passed_without_waiting_for_the_rest_of_the_job(self):
        running = job("in_progress", None, steps=[step(name="Build iOS receiver app"), step(),
                                                  step(status="in_progress", name="Build macOS receiver app")])
        run = FakeRun([[job("in_progress", None, steps=[step(status="in_progress")])], [running]])
        passed, _, attempt = run.wait()
        self.assertEqual((passed, attempt), (True, 1))
        self.assertEqual(run.polls, 2)

    def test_a_failed_or_skipped_step_fails_at_once(self):
        for conclusion in ["failure", "skipped", "cancelled"]:
            with self.subTest(conclusion=conclusion):
                running = job("in_progress", None, steps=[step(conclusion)])
                run = FakeRun([[running]])
                passed, why, _ = run.wait()
                self.assertFalse(passed)
                self.assertIn(conclusion, why)
                self.assertEqual(run.polls, 1)

    def test_a_job_that_passed_without_the_step_fails(self):
        # e.g. the classifier skipped the upload: no products, so no pass.
        for steps in ([], [step(name="Build macOS receiver app")]):
            with self.subTest(steps=steps):
                passed, why, _ = FakeRun([[job(steps=steps)]]).wait()
                self.assertFalse(passed)
                self.assertIn("without its step", why)

    def test_every_other_conclusion_fails(self):
        for conclusion in ["failure", "cancelled", "skipped", "timed_out", "action_required", None]:
            with self.subTest(conclusion=conclusion):
                passed, why, attempt = FakeRun([[job(conclusion=conclusion)]]).wait()
                self.assertFalse(passed)
                self.assertIsNone(attempt)
                self.assertIn(conclusion or "unknown", why)

    def test_the_newest_attempt_decides(self):
        passed, _, attempt = FakeRun([[job(attempt=1), job(attempt=2)]]).wait()
        self.assertEqual((passed, attempt), (True, 2))
        passed, _, _ = FakeRun([[job(attempt=2), job(conclusion="failure", attempt=3)]]).wait()
        self.assertFalse(passed)

    def test_a_reused_earlier_attempt_names_that_attempt(self):
        # Re-running only ios-duo keeps attempt 1's apple-builds and its artifact.
        passed, _, attempt = FakeRun([[job(attempt=2, steps=[step(attempt=1)]), job("in_progress", None, 2, "ios-duo")]]).wait()
        self.assertEqual((passed, attempt), (True, 1))

    def test_missing_invalid_or_future_upload_attempt_fails_closed(self):
        for label in [STEP, f"{STEP} (attempt 0)", f"{STEP} (attempt 3)", f"{STEP} (attempt x)"]:
            with self.subTest(label=label):
                passed, _, attempt = FakeRun([[job(attempt=2, steps=[step(name=label)])]]).wait()
                self.assertFalse(passed)
                self.assertIsNone(attempt)

    def test_a_job_that_never_appears_fails_after_the_grace_period(self):
        run = FakeRun([[job(name="mac-tests")]])
        passed, why, _ = run.wait(timeout=3600)
        self.assertFalse(passed)
        self.assertIn("not part of this run", why)
        self.assertGreaterEqual(run.now, wait_for_job.MISSING_GRACE_SECONDS)
        self.assertLess(run.now, wait_for_job.MISSING_GRACE_SECONDS + 30)

    def test_a_late_job_is_still_found_within_the_grace_period(self):
        passed, _, _ = FakeRun([[], [], [job("queued", None)], [job()]]).wait()
        self.assertTrue(passed)

    def test_times_out_instead_of_waiting_forever(self):
        run = FakeRun([[job("in_progress", None)]])
        passed, why, _ = run.wait(timeout=120, interval=15)
        self.assertFalse(passed)
        self.assertIn("did not finish", why)
        self.assertLessEqual(run.now, 120 + 15)

    def test_transient_api_errors_are_retried_and_persistent_ones_fail(self):
        passed, _, _ = FakeRun([OSError("502")] * 3 + [[job()]]).wait()
        self.assertTrue(passed)
        passed, why, _ = FakeRun([OSError("502")]).wait(timeout=3600)
        self.assertFalse(passed)
        self.assertIn("could not be read", why)

    def test_a_job_without_an_attempt_number_fails(self):
        for attempt in [None, 0, "1"]:
            with self.subTest(attempt=attempt):
                self.assertFalse(FakeRun([[job(attempt=attempt)]]).wait()[0])


class Main(unittest.TestCase):
    def test_output_is_written_only_on_success(self):
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "out"
            output.write_text("")
            env = {k: os.environ.get(k) for k in ("GH_TOKEN", "GITHUB_REPOSITORY", "GITHUB_RUN_ID")}
            os.environ.update(GH_TOKEN="x", GITHUB_REPOSITORY="o/r", GITHUB_RUN_ID="1",
                              WAIT_TIMEOUT_SECONDS="0", WAIT_INTERVAL_SECONDS="0")
            original = wait_for_job.github_jobs
            try:
                wait_for_job.github_jobs = lambda: [job(conclusion="failure")]
                self.assertEqual(wait_for_job.main(["w", "apple-builds", STEP, str(output)]), 1)
                self.assertEqual(output.read_text(), "")
                wait_for_job.github_jobs = lambda: [job(attempt=3)]
                self.assertEqual(wait_for_job.main(["w", "apple-builds", STEP, str(output)]), 0)
                self.assertEqual(output.read_text(), "attempt=3\n")
            finally:
                wait_for_job.github_jobs = original
                for key in ("WAIT_TIMEOUT_SECONDS", "WAIT_INTERVAL_SECONDS"):
                    os.environ.pop(key, None)
                for key, value in env.items():
                    if value is None:
                        os.environ.pop(key, None)
                    else:
                        os.environ[key] = value


class Workflow(unittest.TestCase):
    """tests.yml hands ios-duo the products of the attempt this script names."""

    text = (ROOT / ".github/workflows/tests.yml").read_text(encoding="utf-8")

    def block(self, name):
        return re.search(rf"^  {name}:\n(.*?)(?=^  [\w-]+:\n|\Z)", self.text, re.M | re.S).group(1)

    def test_ios_duo_waits_for_apple_builds_and_downloads_that_attempt(self):
        duo = self.block("duo-tests")
        self.assertIn(f"python3 -I scripts/ci/wait_for_job.py apple-builds \"{STEP}\" \"$GITHUB_OUTPUT\"", duo)
        # The step it waits for is apple-builds' upload, and nothing it needs comes after it.
        builds = self.block("apple-builds")
        self.assertIn(f"- name: {UPLOAD_LABEL}\n", builds)
        after = builds[builds.index(f"- name: {UPLOAD_LABEL}\n"):]
        self.assertNotIn("ios-sim-products", after[after.index("\n      - name:", 10):])
        self.assertIn("name: ios-sim-products-${{ steps.build.outputs.attempt }}", duo)
        self.assertIn("actions: read", duo)
        # It runs the products; it never builds.
        self.assertNotRegex(duo, r"xcodebuild (build|build-for-testing|test)\b(?!-without-building)")
        self.assertIn("xcodebuild test-without-building", duo)
        self.assertIn('-xctestrun "$XCTESTRUN"', duo)
        self.assertNotIn("needs: [", duo.split("\n")[0])

    def test_apple_builds_uploads_under_its_own_attempt(self):
        builds = self.block("apple-builds")
        self.assertIn("name: ios-sim-products-${{ github.run_attempt }}", builds)
        self.assertIn("if-no-files-found: error", builds)
        # The iOS build runs whenever ios-duo might, so its products always exist for it.
        upload_if = re.search(re.escape(f"- name: {UPLOAD_LABEL}") + r"\n\s+if: \$\{\{ (.*?) \}\}", builds).group(1)
        duo_if = re.search(r"^    if: \$\{\{ (.*?) \}\}$", self.block("ios-duo"), re.M).group(1)
        self.assertIn("needs.changes.result != 'success'", upload_if)
        self.assertIn("needs.changes.outputs.ios_ui != 'false'", upload_if)
        self.assertIn("needs.changes.outputs.ios_ui != 'false'", duo_if)


if __name__ == "__main__":
    unittest.main()
