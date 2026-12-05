#!/usr/bin/env python3
"""duo_shards.py: the Duo suite's two shards cover it exactly once, and the verdict fails closed."""
from __future__ import annotations

import re
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import duo_shards  # noqa: E402
from ui_selection import CI_CLASSES  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]


METHODS = duo_shards.test_methods(duo_shards.read_sources())
FULL = list(CI_CLASSES)
PLANS = {s: duo_shards.plan(s, FULL, METHODS) for s in duo_shards.SHARDS}


def job(name, conclusion="success", attempt=1, status="completed", tested=None, step="success"):
    out = {"name": name, "status": status, "conclusion": conclusion, "run_attempt": attempt}
    if name.startswith("duo-tests ("):
        products = attempt if tested is None else tested
        out["steps"] = [{"name": "Choose the UI tests", "conclusion": "success"},
                        {"name": f"UI tests on iPhone Duo (products of attempt {products})", "conclusion": step}]
    return out


def passing(builds=1, shards=(1, 1), tested=None):
    return [job("apple-builds", attempt=builds)] + [
        job(f"duo-tests ({n})", attempt=a, tested=builds if tested is None else tested)
        for n, a in zip(duo_shards.SHARDS, shards)]


class Plan(unittest.TestCase):
    def test_every_class_unless_a_pull_request_into_dev_or_a_feature_branch_narrows_it(self):
        full = list(CI_CLASSES)
        self.assertEqual(duo_shards.classes("success", "pull_request", "dev", "AdaptiveLayoutTests", CI_CLASSES),
                         ["AdaptiveLayoutTests"])
        self.assertEqual(duo_shards.classes("success", "pull_request", "feature/x", "DemoModeSmokeTests", CI_CLASSES),
                         ["DemoModeSmokeTests"])
        for changes, event, base, selected in [
            ("failure", "pull_request", "dev", "AdaptiveLayoutTests"),
            ("success", "pull_request", "main", "AdaptiveLayoutTests"),
            ("success", "pull_request", "release/2.3.0", "AdaptiveLayoutTests"),
            ("success", "push", "", "AdaptiveLayoutTests"),
            ("success", "workflow_dispatch", "", "AdaptiveLayoutTests"),
            ("success", "pull_request", "dev", ""),
            ("success", "pull_request", "dev", "AdaptiveLayoutTests UnknownTests"),
        ]:
            with self.subTest(changes=changes, event=event, base=base, selected=selected):
                self.assertEqual(duo_shards.classes(changes, event, base, selected, CI_CLASSES), full)

    def test_the_sources_give_every_ci_test_method(self):
        # The 33 the hosted Duo ran in run 47511597459 (23 + 10, the extension's included).
        by_class = {c: [m for m in METHODS if m.startswith(c + "/")] for c in CI_CLASSES}
        self.assertEqual(len(by_class["AdaptiveLayoutTests"]), 23)
        self.assertEqual(len(by_class["DemoModeSmokeTests"]), 10)
        self.assertIn("DemoModeSmokeTests/testStagePeekAllAppsFromTheGridsLastIconCoversThePeekAndGoesBack", METHODS)
        self.assertEqual(len(set(METHODS)), len(METHODS))

    def test_the_parser_keeps_owners_and_ignores_what_xctest_does_not_run(self):
        sources = {"A.swift": "final class ATests: XCTestCase {\n    func testOne() {}\n"
                              "    @MainActor\n    func testTwo() throws {}\n    private func testHidden() {}\n"
                              "    func testWithArgument(_ x: Int) {}\n    static func testStatic() {}\n}\n"
                              "extension ATests {\n    @MainActor func testThree() {}\n}\n"
                              "extension XCUIApplication {\n    func helper() {}\n}\n"}
        self.assertEqual(duo_shards.test_methods(sources), ["ATests/testOne", "ATests/testTwo", "ATests/testThree"])

    def test_the_shards_split_the_selection_without_overlap_or_gaps(self):
        one, two = PLANS[1], PLANS[2]
        tests_one, tests_two = one["expect_tests"].split(), two["expect_tests"].split()
        self.assertEqual(sorted(tests_one + tests_two), sorted(m for m in METHODS if m.split("/")[0] in FULL))
        self.assertFalse(set(tests_one) & set(tests_two))
        self.assertEqual(tests_two, [m for m in METHODS if m in duo_shards.SHARD_TWO])
        self.assertEqual(sorted(tests_two), sorted(duo_shards.SHARD_TWO))
        for p, tests in ((one, tests_one), (two, tests_two)):
            # One -only-testing per method, nothing class-wide (-only-testing wins over -skip-testing).
            self.assertEqual(p["args"].split(), [f"-only-testing:{duo_shards.TARGET}/{t}" for t in tests])
        self.assertEqual(one["expect_classes"].split(), FULL)
        self.assertEqual((one["empty"], two["empty"]), ("false", "false"))

    def test_a_new_test_lands_in_the_first_shard(self):
        methods = METHODS + ["AdaptiveLayoutTests/testSomethingNew"]
        self.assertIn("AdaptiveLayoutTests/testSomethingNew", duo_shards.plan(1, FULL, methods)["expect_tests"].split())
        self.assertNotIn("testSomethingNew", duo_shards.plan(2, FULL, methods)["args"])

    def test_a_narrowed_selection_keeps_only_its_classes_in_each_shard(self):
        demo = duo_shards.plan(2, ["DemoModeSmokeTests"], METHODS)
        self.assertTrue(demo["expect_tests"])
        self.assertTrue(all(t.startswith("DemoModeSmokeTests/") for t in demo["expect_tests"].split()))
        first = duo_shards.plan(1, ["DemoModeSmokeTests"], METHODS)
        self.assertNotIn("AdaptiveLayoutTests", first["args"])
        self.assertEqual(first["expect_classes"], "DemoModeSmokeTests")
        # A shard with nothing of the selection runs nothing, and says so.
        nothing = duo_shards.plan(2, [], METHODS)
        self.assertEqual((nothing["args"], nothing["empty"]), ("", "true"))
        with self.assertRaises(ValueError):
            duo_shards.plan(3, FULL, METHODS)

    def test_every_second_shard_test_exists_in_a_ci_class(self):
        for entry in duo_shards.SHARD_TWO:
            with self.subTest(entry=entry):
                self.assertIn(entry.split("/")[0], CI_CLASSES)
                self.assertIn(entry, METHODS, f"{entry} is not a test in iOSUITests")
        self.assertEqual(len(set(duo_shards.SHARD_TWO)), len(duo_shards.SHARD_TWO))

    def test_the_cli_writes_the_plan(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "out"
            import os
            env = {"CHANGES": "success", "EVENT": "push", "BASE": "", "SELECTED": ""}
            saved = {k: os.environ.get(k) for k in env}
            os.environ.update(env)
            try:
                self.assertEqual(duo_shards.main(["duo_shards.py", "plan", "2", str(out)]), 0)
                self.assertEqual(duo_shards.main(["duo_shards.py", "plan", "0", str(out)]), 0)
                self.assertEqual(duo_shards.main(["duo_shards.py", "plan", "9", str(out)]), 1)
            finally:
                for k, v in saved.items():
                    if v is None:
                        os.environ.pop(k, None)
                    else:
                        os.environ[k] = v
            lines = out.read_text().splitlines()
            self.assertIn(f"classes={' '.join(CI_CLASSES)}", lines)
            self.assertIn("empty=false", lines)
            self.assertEqual(sum(1 for line in lines if line.startswith("classes=")), 2)


class Verdict(unittest.TestCase):
    def test_both_shards_passed_on_the_latest_products(self):
        self.assertEqual(duo_shards.verdict(passing(), PLANS)[0::2], (True, 1))
        # A shard re-run after the build is fine; so is a re-run of both.
        self.assertEqual(duo_shards.verdict(passing(builds=1, shards=(1, 2)), PLANS)[0::2], (True, 1))
        self.assertEqual(duo_shards.verdict(passing(builds=2, shards=(2, 2)), PLANS)[0::2], (True, 2))

    def test_a_shard_that_tested_other_products_fails(self):
        # Re-run after the build, but it downloaded the older upload: its step says so.
        jobs = [job("apple-builds", attempt=2), job("duo-tests (1)", attempt=2),
                job("duo-tests (2)", attempt=2, tested=1)]
        passed, why, built = duo_shards.verdict(jobs, PLANS)
        self.assertFalse(passed)
        self.assertIsNone(built)
        self.assertIn("duo-tests (2) tested the products of attempt 1", why)
        self.assertIn("re-run", why)
        # Kept from before a rebuild.
        self.assertFalse(duo_shards.verdict(passing(builds=2, shards=(2, 1), tested=1), PLANS)[0])

    def test_a_shard_whose_tests_did_not_run_fails(self):
        for step in ("skipped", "failure", None):
            with self.subTest(step=step):
                jobs = passing()
                jobs[1] = job("duo-tests (1)", step=step)
                passed, why, _ = duo_shards.verdict(jobs, PLANS)
                self.assertFalse(passed)
                self.assertIn("duo-tests (1)", why)
        no_step = passing()
        no_step[2] = {**no_step[2], "steps": [{"name": "Choose the UI tests", "conclusion": "success"}]}
        self.assertFalse(duo_shards.verdict(no_step, PLANS)[0])
        unnamed = passing()
        unnamed[2] = {**unnamed[2], "steps": [{"name": "UI tests on iPhone Duo (products of attempt )",
                                               "conclusion": "success"}]}
        self.assertFalse(duo_shards.verdict(unnamed, PLANS)[0])

    def test_a_shard_with_an_empty_plan_must_have_skipped_its_tests(self):
        plans = {1: PLANS[1], 2: duo_shards.plan(2, [], METHODS)}
        skipped = passing()
        skipped[2] = job("duo-tests (2)", step="skipped")
        self.assertTrue(duo_shards.verdict(skipped, plans)[0])
        self.assertFalse(duo_shards.verdict(passing(), plans)[0])

    def test_a_failed_skipped_unfinished_or_missing_shard_fails(self):
        for change in ({"conclusion": "failure"}, {"conclusion": "skipped"}, {"conclusion": "cancelled"},
                       {"status": "in_progress", "conclusion": None}, None):
            for shard in duo_shards.SHARDS:
                with self.subTest(change=change, shard=shard):
                    name = f"duo-tests ({shard})"
                    jobs = [j for j in passing() if j["name"] != name]
                    if change is not None:
                        jobs.append({**job(name), **change})
                    passed, why, _ = duo_shards.verdict(jobs, PLANS)
                    self.assertFalse(passed)
                    self.assertIn(name, why)

    def test_missing_builds_or_an_unknown_shard_fails(self):
        self.assertFalse(duo_shards.verdict([j for j in passing() if j["name"] != "apple-builds"], PLANS)[0])
        self.assertFalse(duo_shards.verdict(passing() + [job("duo-tests (3)")], PLANS)[0])
        self.assertFalse(duo_shards.verdict([{**j, "run_attempt": None} if j["name"] == "apple-builds" else j
                                             for j in passing()], PLANS)[0])

    def test_the_cli_fails_closed(self):
        def broken(path):
            raise OSError("api down")
        import os
        duo_shards.sleep, saved_sleep = (lambda seconds: None), duo_shards.sleep
        self.addCleanup(setattr, duo_shards, "sleep", saved_sleep)
        saved = {k: os.environ.get(k) for k in ("GITHUB_REPOSITORY", "GITHUB_RUN_ID")}
        os.environ.update({"GITHUB_REPOSITORY": "o/r", "GITHUB_RUN_ID": "7"})
        try:
            with tempfile.TemporaryDirectory() as tmp:
                out = Path(tmp) / "out"
                self.assertEqual(duo_shards.main(["x", "verify", str(out)], api=broken), 1)
                self.assertFalse(out.exists())
                self.assertEqual(duo_shards.main(["x", "verify", str(out)],
                                                 api=lambda path: {"jobs": passing(builds=2, shards=(2, 2), tested=1)}), 1)
                self.assertFalse(out.exists())
                self.assertEqual(duo_shards.main(["x", "verify", str(out)], api=lambda path: {"jobs": passing()}), 0)
                self.assertEqual(out.read_text(), "products_attempt=1\n")
                self.assertEqual(duo_shards.main(["x"], api=broken), 2)
        finally:
            for k, v in saved.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v


if __name__ == "__main__":
    unittest.main()
