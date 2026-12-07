"""Batched dev pushes: classify_pr_paths.py --anchors and dev_anchors.py.

python3 -m unittest discover -s scripts/ci -p 'test_*.py'
"""
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dev_anchors  # noqa: E402
from classify_pr_paths import JOBS  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
CLASSIFIER = Path(__file__).resolve().parent / "classify_pr_paths.py"
TESTS_YML = ROOT / ".github/workflows/tests.yml"
RT = "release_tooling"
REPO = "owner/repo"


class AnchoredDevPush(unittest.TestCase):
    """classify_pr_paths.py --github OUT --anchors FILE against real repositories."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = Path(self.tmp.name) / "repo"
        self.repo.mkdir()
        self.git("init", "-q", "-b", "dev")
        self.git("config", "user.email", "ci@example.invalid")
        self.git("config", "user.name", "CI")
        self.base = self.commit({"README.md": "readme\n", "Mac/A.swift": "a\n", "iOS/B.swift": "b\n",
                                 "Shared/P.swift": "p\n", "AndroidReceiver/app/M.kt": "m\n"})

    def tearDown(self):
        self.tmp.cleanup()

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.repo, check=True, capture_output=True, text=True).stdout.strip()

    def commit(self, files):
        for name, text in files.items():
            path = self.repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "change")
        return self.git("rev-parse", "HEAD")

    def run_cli(self, anchors, event="push", ref="refs/heads/dev", raw=None):
        out = Path(self.tmp.name) / "out"
        out.unlink(missing_ok=True)
        anchors_file = Path(self.tmp.name) / "anchors.json"
        anchors_file.write_text(raw if raw is not None else json.dumps(anchors))
        env = {**os.environ, "GITHUB_EVENT_NAME": event, "GITHUB_REF": ref, "GITHUB_BASE_REF": "",
               "PUSH_BEFORE": ""}
        env.pop("GITHUB_STEP_SUMMARY", None)
        result = subprocess.run([sys.executable, "-I", str(CLASSIFIER), "--github", str(out), "--anchors",
                                 str(anchors_file)], cwd=self.repo, env=env, capture_output=True, text=True)
        if result.returncode != 0:
            self.assertFalse(out.exists(), "a failure writes no selection")
            return None
        values = dict(line.split("=", 1) for line in out.read_text().splitlines())
        self.assertEqual(set(values), set(JOBS) | {"reason", "ios_ui_tests"})
        self.reason = values["reason"]
        return {job for job in JOBS if values[job] == "true"}

    def all_at(self, sha):
        return {job: [sha] for job in JOBS}

    def test_one_merge_after_a_fully_passed_commit(self):
        self.commit({"Mac/A.swift": "changed\n"})
        self.assertEqual(self.run_cli(self.all_at(self.base)), {"mac", RT})

    def test_docs_after_a_cancelled_ios_run_still_tests_ios(self):
        # The iOS merge's run was cancelled by the docs merge: nothing passed on it,
        # so the anchors stay on base and the docs push covers the iOS change too.
        self.commit({"iOS/B.swift": "changed\n"})
        self.commit({"README.md": "more\n"})
        self.assertEqual(self.run_cli(self.all_at(self.base)), {"mac", "ios_build", "ios_ui", RT})

    def test_each_job_against_its_own_anchor(self):
        android_change = self.commit({"AndroidReceiver/app/M.kt": "changed\n"})
        # Android's run on that commit was cancelled before android passed; the others passed.
        anchors = {**self.all_at(android_change), "android": [self.base]}
        self.commit({"Mac/A.swift": "changed\n"})
        self.assertEqual(self.run_cli(anchors), {"mac", "android", RT})
        self.assertIn(f"android: changed since {self.base[:12]}", self.reason)

    def test_newest_ancestor_anchor_wins(self):
        mac_change = self.commit({"Mac/A.swift": "changed\n"})
        self.commit({"README.md": "more\n"})
        # Newest first: mac passed on mac_change, so the docs commit after it needs nothing.
        anchors = {job: [mac_change, self.base] for job in JOBS}
        self.assertEqual(self.run_cli(anchors), set())

    def test_a_job_without_an_anchor_runs(self):
        self.commit({"README.md": "more\n"})
        anchors = self.all_at(self.base)
        del anchors["android"]
        anchors["press_kit"] = []
        self.assertEqual(self.run_cli(anchors), {"android", "press_kit"})
        self.assertIn("android: no earlier pass", self.reason)

    def test_anchors_that_are_not_ancestors_are_ignored(self):
        self.git("checkout", "-q", "-b", "side")
        side = self.commit({"Mac/A.swift": "side\n"})
        self.git("checkout", "-q", "dev")
        self.commit({"README.md": "more\n"})
        unknown = "f" * 40
        anchors = {job: [unknown, side] for job in JOBS}
        self.assertEqual(self.run_cli(anchors), set(JOBS))
        anchors = {job: [side, self.base] for job in JOBS}
        self.assertEqual(self.run_cli(anchors), set())

    def test_a_rerun_of_the_anchor_commit_runs_everything(self):
        head = self.git("rev-parse", "HEAD")
        self.assertEqual(self.run_cli(self.all_at(head)), set(JOBS))

    def test_shared_changes_since_any_anchor_run_every_app_job(self):
        self.commit({"Shared/P.swift": "changed\n"})
        self.commit({"Mac/A.swift": "changed\n"})
        self.assertEqual(self.run_cli(self.all_at(self.base)), set(JOBS) - {"press_kit", "tailnet"})

    def test_ci_changes_since_an_anchor_run_full_ci(self):
        self.commit({"scripts/ci/x.py": "x\n"})
        self.commit({"README.md": "more\n"})
        self.assertEqual(self.run_cli(self.all_at(self.base)), set(JOBS))

    def test_the_ios_build_brings_the_mac_job(self):
        ios_change = self.commit({"iOS/B.swift": "changed\n"})
        anchors = {**self.all_at(ios_change), "ios_build": [self.base]}
        self.commit({"README.md": "more\n"})
        self.assertEqual(self.run_cli(anchors), {"ios_build", "mac"})

    def test_malformed_anchors_fail_without_a_selection(self):
        self.commit({"README.md": "more\n"})
        for raw in ["", "[]", "{\"mac\": \"abc\"}", json.dumps({"mac": ["xyz"]}), json.dumps({"other": []}),
                    json.dumps({"mac": [self.base.upper()]})]:
            with self.subTest(raw=raw):
                self.assertIsNone(self.run_cli(None, raw=raw))

    def test_anchors_for_anything_but_a_dev_push_run_full_ci(self):
        self.commit({"README.md": "more\n"})
        for event, ref in [("pull_request", "refs/pull/1/merge"), ("push", "refs/heads/main"),
                           ("push", "refs/heads/release/2.1.0")]:
            with self.subTest(event=event, ref=ref):
                self.assertEqual(self.run_cli(self.all_at(self.base), event=event, ref=ref), set(JOBS))


def run(run_id, sha, **overrides):
    value = {"id": run_id, "head_sha": sha, "event": "push", "head_branch": "dev",
             "path": ".github/workflows/tests.yml", "repository": {"full_name": REPO},
             "head_repository": {"full_name": REPO}}
    value.update(overrides)
    return value


def job(name, conclusion="success", status="completed", steps=None):
    return {"name": name, "status": status, "conclusion": conclusion, "steps": steps or []}


IOS_STEPS = [{"name": n, "conclusion": "success"} for n in dev_anchors.IOS_BUILD_STEPS]
MAC_STEPS = [{"name": n, "conclusion": "success"} for n in dev_anchors.MAC_BUILD_STEPS]


def mac_jobs(builds_steps=None, tests="success", builds="success"):
    """mac-tests and apple-builds, by default both passed with every step."""
    steps = MAC_STEPS + IOS_STEPS if builds_steps is None else builds_steps
    return [job("mac-tests", tests), job("apple-builds", builds, steps=steps)]


def duo(conclusion="success", suite="complete", status="completed"):
    """ios-duo with its verify step named for the suite it ran (None: no such step)."""
    steps = [] if suite is None else [{"name": f"{dev_anchors.DUO_VERIFY_STEP} ({suite} suite)",
                                       "conclusion": conclusion}]
    return job("ios-duo", conclusion, status, steps)


class CompleteOwed(unittest.TestCase):
    """dev_anchors.complete_owed: a platform pass never clears a complete-suite failure."""

    def owed(self, *duo_jobs, current=999):
        runs = [run(i, f"{i:040x}") for i in range(len(duo_jobs), 0, -1)]  # newest first
        jobs = {i: [j] for i, j in zip(range(len(duo_jobs), 0, -1), duo_jobs)}
        return dev_anchors.complete_owed(runs, lambda r: jobs.get(r["id"], []), REPO, current)

    def test_a_platform_pass_after_a_complete_failure_still_owes_the_complete_suite(self):
        self.assertTrue(self.owed(duo("success", "platform"), duo("failure", "complete")))
        self.assertTrue(self.owed(duo("success", "platform"), duo("success", "platform"),
                                  duo("failure", "complete")))

    def test_a_complete_pass_clears_it(self):
        self.assertFalse(self.owed(duo("success", "complete"), duo("failure", "complete")))
        self.assertFalse(self.owed(duo("success", "platform"), duo("success", "complete"),
                                   duo("failure", "complete")))

    def test_a_failure_whose_suite_is_unknown_counts_as_complete(self):
        self.assertTrue(self.owed(duo("failure", None)))
        self.assertTrue(self.owed(duo("success", "platform"), duo("failure", None)))

    def test_platform_failures_and_non_results_say_nothing_about_the_complete_suite(self):
        self.assertFalse(self.owed(duo("failure", "platform")))
        self.assertFalse(self.owed(duo("cancelled", "complete"), duo("skipped", None)))
        self.assertFalse(self.owed(duo(None, "complete", status="in_progress")))
        # ...so an older complete failure behind them is still owed.
        self.assertTrue(self.owed(duo("cancelled", "complete"), duo("failure", "platform"),
                                  duo("failure", "complete")))

    def test_a_suite_named_differently_is_not_taken_for_complete(self):
        lookalike = job("ios-duo", "success", steps=[{"name": f"{dev_anchors.DUO_VERIFY_STEP}",
                                                       "conclusion": "success"}])
        self.assertTrue(self.owed(lookalike, duo("failure", "complete")))

    def test_only_dev_pushes_of_this_repository_count(self):
        failed = {1: [duo("failure", "complete")]}
        for overrides in ({"head_branch": "main"}, {"event": "pull_request"}, {"path": "other.yml"}):
            with self.subTest(overrides=overrides):
                runs = [run(1, "a" * 40, **overrides)]
                self.assertFalse(dev_anchors.complete_owed(runs, lambda r: failed[r["id"]], REPO, 999))
        self.assertFalse(dev_anchors.complete_owed([run(1, "a" * 40)], lambda r: failed[r["id"]], REPO, 1))


class Anchors(unittest.TestCase):
    """dev_anchors.anchors_from: which earlier jobs count as passes."""

    def anchors(self, runs, jobs, current=999):
        return dev_anchors.anchors_from(runs, lambda r: jobs.get(r["id"], []), REPO, current)

    def test_keys_are_the_classifier_jobs(self):
        self.assertEqual(dev_anchors.KEYS, JOBS)

    def test_only_passed_jobs_count(self):
        a, b = "a" * 40, "b" * 40
        runs = [run(2, b), run(1, a)]
        jobs = {2: mac_jobs(tests="failure") + [job("android", "skipped"), job("ios-duo", "cancelled"),
                    job("release-tooling", status="in_progress", conclusion=None), job("press-kit")],
                1: mac_jobs() + [job("mac"), job("android"), job("ios-duo"), job("release-tooling")]}
        found = self.anchors(runs, jobs)
        # Run 2's apple-builds passed, so its iOS build counts; its mac tests failed, so mac doesn't.
        self.assertEqual(found, {"mac": [a], "ios_build": [b, a], "ios_ui": [a], "android": [a],
                                 "release_tooling": [a], "press_kit": [b], "tailnet": []})

    def test_the_ios_build_needs_both_of_its_steps(self):
        a = "a" * 40
        for steps in ([], IOS_STEPS[:1], [IOS_STEPS[0], {"name": IOS_STEPS[1]["name"], "conclusion": "skipped"}]):
            with self.subTest(steps=steps):
                found = self.anchors([run(1, a)], {1: mac_jobs(MAC_STEPS + steps)})
                self.assertEqual(found["mac"], [a])
                self.assertEqual(found["ios_build"], [])

    def test_mac_needs_the_tests_and_the_receiver_build(self):
        a = "a" * 40
        skipped = [{"name": MAC_STEPS[0]["name"], "conclusion": "skipped"}] + IOS_STEPS
        for jobs in (mac_jobs(tests="failure"), mac_jobs(tests="skipped"), mac_jobs(IOS_STEPS),
                     mac_jobs(skipped), mac_jobs()[:1], mac_jobs()[1:]):
            with self.subTest(jobs=jobs):
                self.assertEqual(self.anchors([run(1, a)], {1: jobs})["mac"], [])

    def test_a_failed_builds_job_proves_none_of_its_steps(self):
        a = "a" * 40
        found = self.anchors([run(1, a)], {1: mac_jobs(builds="failure")})
        self.assertEqual((found["mac"], found["ios_build"]), ([], []))

    def test_the_mac_check_and_runs_from_before_the_split_prove_nothing(self):
        # The `mac` job now only judges mac-tests and apple-builds; before the split it did the
        # work under that name, with the iOS steps inside it. Neither is evidence now.
        a = "a" * 40
        found = self.anchors([run(1, a)], {1: [job("mac", steps=MAC_STEPS + IOS_STEPS)]})
        self.assertEqual((found["mac"], found["ios_build"]), ([], []))

    def test_other_runs_never_count(self):
        a = "a" * 40
        runs = [run(999, a), run(5, a, event="pull_request"), run(6, a, head_branch="main"),
                run(7, a, path=".github/workflows/other.yml"), run(8, a, repository={"full_name": "x/y"}),
                run(9, a, head_repository={"full_name": "fork/repo"})]
        jobs = {i: mac_jobs() + [job("android")] for i in (999, 5, 6, 7, 8, 9)}
        self.assertEqual(self.anchors(runs, jobs), {key: [] for key in JOBS})

    def test_newest_first_without_repeats_and_capped(self):
        shas = [f"{i:040x}" for i in range(8)]
        runs = [run(100 - i, sha) for i, sha in enumerate(shas)] + [run(50, shas[0])]
        jobs = {r["id"]: [job("android")] for r in runs}
        self.assertEqual(self.anchors(runs, jobs)["android"], shas[:dev_anchors.PER_KEY])


class Workflow(unittest.TestCase):
    """tests.yml and dev_anchors.py agree, and batching stays fail-closed."""

    text = TESTS_YML.read_text(encoding="utf-8")

    def test_job_and_step_names_match_tests_yml(self):
        jobs = set(re.findall(r"^  ([\w-]+):\n", self.text, re.M))
        self.assertLessEqual(set(dev_anchors.JOB_KEYS) | {dev_anchors.MAC_TESTS_JOB, dev_anchors.BUILDS_JOB}, jobs)
        builds = re.search(rf"^  {dev_anchors.BUILDS_JOB}:\n(.*?)(?=^  [\w-]+:\n)", self.text, re.M | re.S).group(1)
        for step in dev_anchors.IOS_BUILD_STEPS + dev_anchors.MAC_BUILD_STEPS:
            self.assertIn(f"- name: {step}\n", builds)
        # Every job the classifier can skip is one dev_anchors can anchor.
        keys = {key for keys in dev_anchors.JOB_KEYS.values() for key in keys} | {"mac", "ios_build"}
        self.assertEqual(keys, set(JOBS))

    def test_the_duo_suite_is_in_the_verify_step_name_and_owed_reaches_every_plan(self):
        duo_job = self.text[self.text.index("\n  ios-duo:\n"):self.text.index("\n  integration-report:\n")]
        self.assertIn(f"- name: {dev_anchors.DUO_VERIFY_STEP} (${{{{ steps.select.outputs.classes == "
                      "'platform-suite' && 'platform suite' || 'complete suite' }})\n", duo_job)
        # Every plan (both shards, ios-duo's choice and its verify) sees the same owed value.
        self.assertEqual(self.text.count("DUO_COMPLETE_OWED: ${{ needs.changes.outputs.duo_complete_owed }}"),
                         self.text.count("python3 -I scripts/ci/duo_shards.py "))
        self.assertIn('[[ "$owed" == false ]] || owed=true', self.text)
        self.assertIn('"$RUNNER_TEMP/anchors.json" "$RUNNER_TEMP/duo-owed"', self.text)

    def test_dev_pushes_use_dev_copies_and_fall_back_to_full_ci(self):
        self.assertIn("git show 'HEAD^1:scripts/ci/dev_anchors.py'", self.text)
        self.assertIn("full_ci \"the base branch's classifier predates batched dev pushes\"", self.text)
        self.assertIn("full_ci \"the anchors could not be read\"", self.text)
        self.assertIn("args+=(--anchors \"$RUNNER_TEMP/anchors.json\")", self.text)
        # One group per ref; a dev run in progress is never cancelled, only the pushes queued behind it.
        self.assertRegex(self.text, r"concurrency:\n  group: tests-\$\{\{ github\.ref \}\}\n"
                                    r"  cancel-in-progress: \$\{\{ !\(github\.event_name == 'push' && "
                                    r"github\.ref == 'refs/heads/dev'\) \}\}\n")

    def test_a_failed_gate_is_reported_on_every_dev_push(self):
        jobs = re.findall(r"^  ([\w-]+):\n", self.text[self.text.index("\njobs:\n"):], re.M)
        report = self.text[self.text.index("\n  integration-report:\n"):]
        needs = re.search(r"needs: \[([^\]]*)\]", report).group(1).split(", ")
        # It waits for every other job, so none can fail unreported.
        # promotion-gate reports promotions, not the dev gate, and runs after the same jobs.
        self.assertEqual(set(needs), set(jobs) - {"integration-report", "promotion-gate"})
        self.assertIn("if: ${{ always() && github.event_name == 'push' && github.ref == 'refs/heads/dev' }}", report)
        self.assertIn('map(select(.value.result == "failure"))', report)
        # A run cancelled for a newer push never closes the issue.
        self.assertIn('if [[ "$cancelled" == 0 && -n "$issue" ]]; then', report)


if __name__ == "__main__":
    unittest.main()
