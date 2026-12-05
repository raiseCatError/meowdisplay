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


def job(name, conclusion="success", attempt=1, status="completed"):
    return {"name": name, "status": status, "conclusion": conclusion, "run_attempt": attempt}


def passing(builds=1, shards=(1, 1)):
    return [job("apple-builds", attempt=builds)] + [job(f"duo-tests ({n})", attempt=a)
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

    def test_the_shards_split_the_selection_without_overlap_or_gaps(self):
        full = list(CI_CLASSES)
        one, two = duo_shards.plan(1, full), duo_shards.plan(2, full)
        self.assertEqual(one["expect_classes"].split(), full)
        self.assertEqual(two["expect_tests"].split(), list(duo_shards.SHARD_TWO))
        skipped = [a.split(":", 1)[1] for a in one["args"].split() if a.startswith("-skip-testing:")]
        only_two = [a.split(":", 1)[1] for a in two["args"].split() if a.startswith("-only-testing:")]
        self.assertEqual(skipped, only_two, "shard 1 skips exactly what shard 2 runs")
        self.assertEqual(only_two, [f"{duo_shards.TARGET}/{t}" for t in duo_shards.SHARD_TWO])
        self.assertEqual([a for a in one["args"].split() if a.startswith("-only-testing:")],
                         [f"-only-testing:{duo_shards.TARGET}/{c}" for c in full])
        self.assertEqual((one["empty"], two["empty"]), ("false", "false"))

    def test_a_narrowed_selection_keeps_only_its_classes_in_each_shard(self):
        demo = duo_shards.plan(2, ["DemoModeSmokeTests"])
        self.assertTrue(all(t.startswith("DemoModeSmokeTests/") for t in demo["expect_tests"].split()))
        self.assertTrue(demo["expect_tests"])
        first = duo_shards.plan(1, ["DemoModeSmokeTests"])
        self.assertNotIn("AdaptiveLayoutTests", first["args"])
        # A shard with nothing of the selection runs nothing, and says so.
        nothing = duo_shards.plan(2, [])
        self.assertEqual((nothing["args"], nothing["empty"]), ("", "true"))
        with self.assertRaises(ValueError):
            duo_shards.plan(3, list(CI_CLASSES))

    def test_every_second_shard_test_exists_in_a_ci_class(self):
        sources = {path.name: path.read_text() for path in (ROOT / "iOSUITests").glob("*.swift")}
        for entry in duo_shards.SHARD_TWO:
            cls, name = entry.split("/")
            with self.subTest(entry=entry):
                self.assertIn(cls, CI_CLASSES)
                self.assertTrue(any(re.search(rf"\bclass {cls}\b", text) and re.search(rf"\bfunc {name}\(\)", text)
                                    for text in sources.values()), f"{entry} is not a test in iOSUITests")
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
        self.assertEqual(duo_shards.verdict(passing())[0::2], (True, 1))
        # A shard re-run after the build is fine; so is a re-run of both.
        self.assertEqual(duo_shards.verdict(passing(builds=1, shards=(1, 2)))[0::2], (True, 1))
        self.assertEqual(duo_shards.verdict(passing(builds=2, shards=(2, 2)))[0::2], (True, 2))

    def test_a_shard_that_tested_older_products_fails(self):
        passed, why, built = duo_shards.verdict(passing(builds=2, shards=(2, 1)))
        self.assertFalse(passed)
        self.assertIsNone(built)
        self.assertIn("duo-tests (2)", why)
        self.assertIn("re-run", why)

    def test_a_failed_skipped_unfinished_or_missing_shard_fails(self):
        for change in ({"conclusion": "failure"}, {"conclusion": "skipped"}, {"conclusion": "cancelled"},
                       {"status": "in_progress", "conclusion": None}, None):
            for shard in duo_shards.SHARDS:
                with self.subTest(change=change, shard=shard):
                    name = f"duo-tests ({shard})"
                    jobs = [j for j in passing() if j["name"] != name]
                    if change is not None:
                        jobs.append({**job(name), **change})
                    passed, why, _ = duo_shards.verdict(jobs)
                    self.assertFalse(passed)
                    self.assertIn(name, why)

    def test_missing_builds_or_an_unknown_shard_fails(self):
        self.assertFalse(duo_shards.verdict([j for j in passing() if j["name"] != "apple-builds"])[0])
        self.assertFalse(duo_shards.verdict(passing() + [job("duo-tests (3)")])[0])
        self.assertFalse(duo_shards.verdict([{**j, "run_attempt": None} if j["name"] == "apple-builds" else j
                                             for j in passing()])[0])

    def test_the_cli_fails_closed(self):
        def broken(path):
            raise OSError("api down")
        import os
        saved = {k: os.environ.get(k) for k in ("GITHUB_REPOSITORY", "GITHUB_RUN_ID")}
        os.environ.update({"GITHUB_REPOSITORY": "o/r", "GITHUB_RUN_ID": "7"})
        try:
            with tempfile.TemporaryDirectory() as tmp:
                out = Path(tmp) / "out"
                self.assertEqual(duo_shards.main(["x", "verify", str(out)], api=broken), 1)
                self.assertFalse(out.exists())
                self.assertEqual(duo_shards.main(["x", "verify", str(out)],
                                                 api=lambda path: {"jobs": passing(builds=2, shards=(1, 2))}), 1)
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
