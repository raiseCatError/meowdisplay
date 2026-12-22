#!/usr/bin/env python3
"""third_party_notices.py: no package, version or app without its license texts."""
from __future__ import annotations

import plistlib
import re
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import third_party_notices as notices  # noqa: E402

ROOT = notices.ROOT
PROJECT = (ROOT / "project.yml").read_text(encoding="utf-8")


class Pins(unittest.TestCase):
    def test_every_pinned_package_has_an_entry(self):
        notices.check_pins(notices.pins(), PROJECT)

    def test_a_new_package_needs_its_license_read(self):
        resolved = {**notices.pins(), "swift-nio": ("2.0.0", "a" * 40)}
        with self.assertRaisesRegex(notices.Problem, "swift-nio.*Read the new package's license"):
            notices.check_pins(resolved, PROJECT)

    def test_a_removed_package_loses_its_entry(self):
        resolved = notices.pins()
        del resolved["swift-crypto"]
        with self.assertRaisesRegex(notices.Problem, "swift-crypto"):
            notices.check_pins(resolved, PROJECT)

    def test_a_version_raised_in_one_place_only_fails(self):
        version = notices.pins()["sparkle"][0]
        self.assertIn(version, PROJECT)
        with self.assertRaisesRegex(notices.Problem, "different versions"):
            notices.check_pins(notices.pins(), PROJECT.replace(version, "99.0.0"))

    def test_a_version_range_fails(self):
        loose = re.sub(r"exactVersion: ", "from: ", PROJECT, count=1)
        with self.assertRaisesRegex(notices.Problem, "exact package versions"):
            notices.check_pins(notices.pins(), loose)


class Committed(unittest.TestCase):
    """What can be checked without the packages; apple-builds compares the full text."""

    def test_the_notices_name_the_pinned_versions(self):
        resolved = notices.pins()
        for app, path in notices.NOTICES.items():
            expected = [notices.heading(i, *resolved[i]) for i in sorted(resolved) if app in notices.PACKAGES[i].apps]
            self.assertEqual(notices.headings(path.read_text(encoding="utf-8")), expected, path)

    def test_the_notices_carry_every_vendored_text(self):
        for app, path in notices.NOTICES.items():
            text = path.read_text(encoding="utf-8")
            for package in notices.PACKAGES.values():
                for extra in (t for t in package.texts if t.extra and app in package.apps):
                    self.assertIn(notices.read(ROOT, extra), text, f"{path}: {extra.title}")

    def test_the_project_puts_both_files_in_every_app(self):
        targets = re.split(r"^  (?=\w+:$)", PROJECT[PROJECT.index("\ntargets:"):], flags=re.M)
        apps = {t.split(":")[0]: t for t in targets if re.search(r"^    type: application$", t, re.M)}
        self.assertEqual(set(apps), {"OpenSidecarMac", "OpenSidecarMacReceiver", "OpenSidecariOS"})
        for name, target in apps.items():
            self.assertIn("      - path: LICENSE\n        buildPhase: resources\n", target, name)
            folder = "iOS" if name == "OpenSidecariOS" else "MacReceiver"
            self.assertRegex(target, rf"(?m)^      - (path: )?{folder}$", name)
        self.assertNotIn("*.txt", PROJECT)

    def test_the_workflows_check_packages_and_apps(self):
        def workflow(name):
            return (ROOT / ".github/workflows" / name).read_text(encoding="utf-8")
        tests = workflow("tests.yml")
        self.assertIn('third_party_notices.py check "$RUNNER_TEMP/spm"', tests)
        self.assertIn('third_party_notices.py app "$sender" "$receiver" "$ios"', tests)
        self.assertIn('third_party_notices.py app "${apps[0]}"', workflow("release-ios.yml"))
        self.assertIn("export MEOW_CHECK_NOTICES=1", workflow("release-mac.yml"))
        bundle = "third_party_notices.py app AndroidReceiver/app/build/outputs/bundle/release/app-release.aab"
        self.assertIn(bundle, tests)
        self.assertIn('third_party_notices.py app "$aab"', workflow("release-android.yml"))


class Packages(unittest.TestCase):
    """Rendering from checkouts, with packages made for the test."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.packages = Path(folder.name)
        self.resolved = {}
        for identity, package in notices.PACKAGES.items():
            files = {t.path: f"/* Copyright {identity} */ int x;" if t.comment else f"{t.title} of {identity}"
                     for t in package.texts if not t.extra}
            if package.vendored:
                files[package.vendored[0]] = f"at revision {package.vendored[1]}"
            self.resolved[identity] = ("1.0.0", self.checkout(identity, files))

    def checkout(self, identity, files):
        folder = self.packages / "checkouts" / (identity.capitalize() if identity == "sparkle" else identity)
        for path, text in files.items():
            (folder / path).parent.mkdir(parents=True, exist_ok=True)
            (folder / path).write_text(text)
        git = ["git", "-C", str(folder), "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"]
        subprocess.run(["git", "init", "-q", str(folder)], check=True)
        subprocess.run([*git, "add", "-A"], check=True)
        subprocess.run([*git, "commit", "-qm", "package"], check=True)
        return notices.revision(folder)

    def test_each_app_lists_what_it_links(self):
        mac, ios = (notices.render(app, self.packages, self.resolved) for app in ("mac", "ios"))
        self.assertIn("LICENSE of sparkle", mac)
        self.assertNotIn("sparkle", ios.lower())
        for text in (mac, ios):
            for expected in ("NOTICE.txt of swift-asn1", "LICENSE.txt of swift-certificates", "Copyright swift-crypto",
                             "Rich Felker", "the fiat-crypto authors", "Philip Poloczek", "gcobc12677",
                             "kdbhalala", "nmt3325"):
                self.assertIn(expected, text)
            self.assertNotIn("int x;", text)

    def test_another_revision_fails(self):
        self.resolved["sparkle"] = ("1.0.0", "b" * 40)
        with self.assertRaisesRegex(notices.Problem, "Sparkle is checked out at another revision"):
            notices.render("mac", self.packages, self.resolved)

    def test_a_package_nobody_pinned_fails(self):
        (self.packages / "checkouts/swift-nio").mkdir()
        with self.assertRaisesRegex(notices.Problem, "swift-nio"):
            notices.render("mac", self.packages, self.resolved)

    def test_a_missing_license_file_fails(self):
        (self.packages / "checkouts/swift-asn1/LICENSE.txt").unlink()
        with self.assertRaisesRegex(notices.Problem, "cannot read LICENSE.txt"):
            notices.render("ios", self.packages, self.resolved)

    def test_another_vendored_boringssl_fails(self):
        (self.packages / "checkouts/swift-crypto" / notices.PACKAGES["swift-crypto"].vendored[0]).write_text("other")
        with self.assertRaisesRegex(notices.Problem, "Update the vendored license texts"):
            notices.render("ios", self.packages, self.resolved)

    def test_a_comment_without_a_copyright_fails(self):
        with self.assertRaises(notices.Problem):
            notices.opening_comment("/* just code */ int x;")


class BuiltApps(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)

    def app(self, kind):
        bundle = self.root / f"{kind}.app"
        contents = bundle / "Contents" if kind == "mac" else bundle
        resources = contents / "Resources" if kind == "mac" else bundle
        resources.mkdir(parents=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": f"example.{kind}"}))
        (resources / "LICENSE").write_bytes((ROOT / "LICENSE").read_bytes())
        (resources / notices.NAME).write_bytes(notices.NOTICES[kind].read_bytes())
        return bundle, resources, contents / "Frameworks"

    def test_a_complete_app_passes(self):
        for kind in ("mac", "ios"):
            bundle, _, frameworks = self.app(kind)
            inner = frameworks / "MeowTailnet.framework" / ("Resources" if kind == "mac" else ".")
            inner.mkdir(parents=True)
            (inner / "NOTICES.txt").write_text("notices")
            (frameworks / "libswift_Concurrency.dylib").write_text("")
            self.assertIn(f"ok example.{kind}", notices.check_app(bundle))

    def test_a_missing_or_changed_text_fails(self):
        for kind in ("mac", "ios"):
            bundle, resources, _ = self.app(kind)
            for name in ("LICENSE", notices.NAME):
                original = (resources / name).read_bytes()
                (resources / name).write_bytes(original + b"x")
                with self.assertRaisesRegex(notices.Problem, f"{name} is not"):
                    notices.check_app(bundle)
                (resources / name).unlink()
                with self.assertRaisesRegex(notices.Problem, f"carries no {name}"):
                    notices.check_app(bundle)
                (resources / name).write_bytes(original)
            notices.check_app(bundle)

    def test_an_app_with_the_other_platforms_notices_fails(self):
        bundle, resources, _ = self.app("mac")
        (resources / notices.NAME).write_bytes(notices.NOTICES["ios"].read_bytes())
        with self.assertRaises(notices.Problem):
            notices.check_app(bundle)

    def test_a_framework_no_notice_covers_fails(self):
        for kind, name in (("mac", "Other.framework"), ("ios", "Sparkle.framework")):
            bundle, _, frameworks = self.app(kind)
            (frameworks / name).mkdir(parents=True)
            with self.assertRaisesRegex(notices.Problem, "no notice covers"):
                notices.check_app(bundle)

    def test_tailscale_without_its_notices_fails(self):
        bundle, _, frameworks = self.app("ios")
        (frameworks / "MeowTailnet.framework").mkdir(parents=True)
        with self.assertRaisesRegex(notices.Problem, "carries no NOTICES.txt"):
            notices.check_app(bundle)

    def test_an_android_bundle_carries_both_texts(self):
        bundle = self.root / "app.aab"
        texts = {"base/assets/LICENSE": (ROOT / "LICENSE").read_bytes(),
                 f"base/assets/{notices.NAME}": notices.ANDROID_NOTICES.read_bytes()}

        def write(entries):
            with zipfile.ZipFile(bundle, "w") as archive:
                for name, body in entries.items():
                    archive.writestr(name, body)
        write(texts)
        self.assertIn("ok app.aab", notices.check_app(bundle))
        for name in texts:
            write({k: v for k, v in texts.items() if k != name})
            with self.assertRaisesRegex(notices.Problem, "carries no"):
                notices.check_app(bundle)
            write({**texts, name: b"other"})
            with self.assertRaisesRegex(notices.Problem, "is not "):
                notices.check_app(bundle)
        bundle.write_text("not a zip")
        with self.assertRaisesRegex(notices.Problem, "is not an Android bundle"):
            notices.check_app(bundle)

    def test_the_private_display_header_is_credited(self):
        mac, ios = (path.read_text(encoding="utf-8") for path in (notices.NOTICES["mac"], notices.NOTICES["ios"]))
        credit = "https://github.com/KhaosT/CGVirtualDisplay"
        self.assertIn(credit, mac)
        self.assertNotIn(credit, ios)   # the iPhone app has no virtual display
        self.assertIn(credit, (ROOT / "Mac/CGVirtualDisplayPrivate.h").read_text(encoding="utf-8"))

    def test_a_folder_that_is_no_app_fails(self):
        with self.assertRaisesRegex(notices.Problem, "is not an app"):
            notices.check_app(self.root)


if __name__ == "__main__":
    unittest.main()
