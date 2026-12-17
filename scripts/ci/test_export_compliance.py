"""Tests for export_compliance.py: python3 -m unittest discover -s scripts/ci -p 'test_*.py'"""
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import unittest
import warnings
import zipfile
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import export_compliance as ec  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = Path(__file__).resolve().parent / "export_compliance.py"
USES, CODE = ec.USES, ec.CODE
ISSUED = "1a2b3c4d-5e6f"  # stands in for a code Apple issued, with APPROVED_CODE patched to it
APP = {"CFBundleIdentifier": "com.raisecaterror.meowdisplay.ios", "CFBundleVersion": "1"}


def plist(**keys):
    return plistlib.dumps({**APP, **keys}, fmt=plistlib.FMT_BINARY)


def make_ipa(directory, app_keys, nested=None, apps=("OpenSidecariOS.app",)):
    """An IPA with the given app Info.plist keys and {relative path: keys} for bundles inside it."""
    path = os.path.join(directory, "OpenSidecariOS.ipa")
    with zipfile.ZipFile(path, "w") as archive:
        for app in apps:
            archive.writestr(f"Payload/{app}/Info.plist", plist(**app_keys))
            archive.writestr(f"Payload/{app}/OpenSidecariOS", b"binary")
            for inner, keys in (nested or {}).items():
                archive.writestr(f"Payload/{app}/{inner}/Info.plist", plist(**keys))
    return path


def approved(code=ISSUED):
    return mock.patch.object(ec, "APPROVED_CODE", code)


# Store uploads and export compliance answers outside the reviewed Fastfile: the upload tools, also as
# separate arguments ("fastlane", "pilot"), through fastlane's own classes or Spaceship, and the App
# Store Connect field that holds the answer (fourth review, S1).
UPLOADS = re.compile(r"\baltool\b|iTMSTransporter|\bupload_to_(testflight|app_store)\b|"
                     r"\bfastlane\s+(run\s+)?(pilot|deliver|testflight|appstore)\b|upload-testflight|"
                     r"app-store-connect-action|[\"']fastlane[\"']\s*,\s*([\"']run[\"']\s*,\s*)?[\"'](pilot|deliver|testflight|appstore)\b|"
                     r"\b(Pilot|Deliver)::|\bSpaceship\b|\busesNonExemptEncryption\b|\buses_non_exempt_encryption\b",
                     re.IGNORECASE)


class InfoPlistKeys(unittest.TestCase):
    VALID = [{}, {USES: True, CODE: ISSUED}]
    INVALID = {
        "exempt": {USES: False},
        "exempt with a code": {USES: False, CODE: "1a2b"},
        "YES without a code (90592)": {USES: True},
        "a code without YES": {CODE: "1a2b"},
        "an empty code": {USES: True, CODE: ""},
        "a blank code": {USES: True, CODE: "   "},
        "a padded code": {USES: True, CODE: " 1a2b"},
        "an unexpanded build setting": {USES: True, CODE: "$(EXPORT_COMPLIANCE_CODE)"},
        "an unexpanded variable": {USES: True, CODE: "${CODE}"},
        "a code that is not a string": {USES: True, CODE: 1234},
        "YES as a string": {USES: "YES", CODE: ISSUED},
        "NO as a string": {USES: "NO"},
        "a documentation placeholder": {USES: True, CODE: "<code>"},
        "a code other than the approved one": {USES: True, CODE: "9z9z9z9z"},
    }

    def test_valid_combinations(self):
        with approved():
            for keys in self.VALID:
                self.assertEqual(ec.info_problems({**APP, **keys}), [], keys)

    def test_invalid_combinations(self):
        with approved():
            for name, keys in self.INVALID.items():
                self.assertNotEqual(ec.info_problems({**APP, **keys}), [], name)

    def test_until_apple_issues_a_code_both_keys_must_be_absent(self):
        self.assertIsNone(ec.APPROVED_CODE)
        self.assertEqual(ec.info_problems(dict(APP)), [])
        self.assertRegex("\n".join(ec.info_problems({USES: True, CODE: ISSUED})), r"not the approved code")

    def test_yes_without_a_code_names_the_upload_error(self):
        self.assertRegex("\n".join(ec.info_problems({USES: True})), r"90592.*Leave both keys out")

    def test_exempt_is_refused_as_exempt(self):
        self.assertRegex("\n".join(ec.info_problems({USES: False})), r"declares the app exempt")


class Bundles(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)

    def test_ipa_valid_combinations(self):
        with approved():
            for keys in InfoPlistKeys.VALID:
                self.assertEqual(ec.ipa_problems(make_ipa(self.dir.name, keys)), [], keys)

    def test_ipa_invalid_combinations(self):
        with approved():
            for name, keys in InfoPlistKeys.INVALID.items():
                self.assertNotEqual(ec.ipa_problems(make_ipa(self.dir.name, keys)), [], name)

    def test_duplicate_entries_are_refused(self):
        # zipfile reads the last of two same-named entries; another reader may take the first.
        for inner in ("Info.plist", "Frameworks/MeowTailnet.framework/Info.plist"):
            ipa = os.path.join(self.dir.name, "dup.ipa")
            with warnings.catch_warnings(), zipfile.ZipFile(ipa, "w") as archive:
                warnings.simplefilter("ignore")  # zipfile warns about the duplicate name it is told to write
                archive.writestr(f"Payload/OpenSidecariOS.app/{inner}", plist(**{USES: False}))
                archive.writestr(f"Payload/OpenSidecariOS.app/{inner}", plist())
                if inner != "Info.plist":
                    archive.writestr("Payload/OpenSidecariOS.app/Info.plist", plist())
            self.assertRegex("\n".join(ec.ipa_problems(ipa)), r"more than once", inner)

    def test_paths_that_differ_only_in_case_are_refused(self):
        ipa = os.path.join(self.dir.name, "case.ipa")
        with zipfile.ZipFile(ipa, "w") as archive:
            archive.writestr("Payload/OpenSidecariOS.app/Info.plist", plist())
            archive.writestr("Payload/OpenSidecariOS.app/info.plist", plist(**{USES: False}))
        self.assertRegex("\n".join(ec.ipa_problems(ipa)), r"more than once \(case ignored\)")

    def test_an_app_folder_spelled_two_ways_is_refused(self):
        ipa = make_ipa(self.dir.name, {})
        with zipfile.ZipFile(ipa, "a") as archive:
            archive.writestr("payload/OpenSidecariOS.app/PlugIns/W.appex/Info.plist", plist(**{USES: False}))
        self.assertRegex("\n".join(ec.ipa_problems(ipa)), r"spelled more than one way")

    def test_a_lowercase_payload_folder_is_refused(self):
        ipa = os.path.join(self.dir.name, "lower.ipa")
        with zipfile.ZipFile(ipa, "w") as archive:
            archive.writestr("payload/OpenSidecariOS.app/Info.plist", plist())
        self.assertRegex("\n".join(ec.ipa_problems(ipa)), r"spelled more than one way")

    def test_no_other_code_uploads_to_app_store_connect(self):
        # Every store upload goes through the checked Fastfile lanes (check-fastlane-uploads.rb).
        uploads = UPLOADS
        # The Fastfile, and the checks that name these tools to refuse them.
        reviewed = {"fastlane/Fastfile", "scripts/release/check-fastlane-uploads.rb",
                    "scripts/release/check-release-workflows.rb", "scripts/ci/test_export_compliance.py"}
        listed = subprocess.run(["git", "-C", str(ROOT), "ls-files", "-z"], capture_output=True, check=True).stdout
        found = []
        for name in listed.decode().split("\0"):
            path = ROOT / name
            if not name or name in reviewed or name.endswith(".md") or "/test/" in name or not path.is_file():
                continue
            text = path.read_bytes()
            if b"\0" in text[:8192]:
                continue
            # The whole file at once, comment lines blanked, so an argument list split across lines
            # ("fastlane",\n "pilot") is seen too (fifth review).
            lines = [("" if line.lstrip().startswith(("#", "//")) else line)
                     for line in text.decode("utf-8", errors="replace").split("\n")]
            content = "\n".join(lines)
            for match in uploads.finditer(content):
                number = content.count("\n", 0, match.start()) + 1
                found.append(f"{name}:{number}: {lines[number - 1].strip()}")
        self.assertEqual(found, [])

    def test_the_upload_scan_sees_argument_lists_and_apis(self):
        pattern = UPLOADS
        for line in ['exec "bundle", "exec", "fastlane", "pilot", "distribute"',
                     "system('fastlane', 'deliver', '--submit_for_review')",
                     "Pilot::BuildManager.new.distribute(config)",
                     "Spaceship::ConnectAPI::Build.get(build_id: id)",
                     'patch("builds/#{id}", attributes: { usesNonExemptEncryption: false })']:
            self.assertRegex(line, pattern)
        self.assertRegex('exec "bundle", "exec", "fastlane",\n     "pilot", "upload", "--ipa", ipa', pattern)

    def test_a_lowercase_info_plist_inside_the_app_is_checked(self):
        ipa = make_ipa(self.dir.name, {})
        with zipfile.ZipFile(ipa, "a") as archive:
            archive.writestr("Payload/OpenSidecariOS.app/PlugIns/W.appex/info.plist", plist(**{USES: False}))
        self.assertRegex("\n".join(ec.ipa_problems(ipa)), r"W\.appex/info\.plist: a bundle inside")

    def test_a_bundle_inside_the_app_may_not_set_either_key(self):
        for keys in ({USES: True}, {USES: False}, {CODE: "1a2b"}):
            ipa = make_ipa(self.dir.name, {}, nested={"Frameworks/MeowTailnet.framework": keys})
            self.assertRegex("\n".join(ec.ipa_problems(ipa)), r"MeowTailnet\.framework/Info\.plist: a bundle inside", keys)
        clean = make_ipa(self.dir.name, {}, nested={"Frameworks/MeowTailnet.framework": {}, "PlugIns/W.appex": {}})
        self.assertEqual(ec.ipa_problems(clean), [])

    def test_an_ipa_needs_exactly_one_app(self):
        self.assertNotEqual(ec.ipa_problems(make_ipa(self.dir.name, {}, apps=("A.app", "B.app"))), [])
        empty = os.path.join(self.dir.name, "empty.ipa")
        with zipfile.ZipFile(empty, "w") as archive:
            archive.writestr("Payload/readme.txt", b"")
        self.assertNotEqual(ec.ipa_problems(empty), [])

    def test_an_app_without_info_plist_is_refused(self):
        ipa = os.path.join(self.dir.name, "bare.ipa")
        with zipfile.ZipFile(ipa, "w") as archive:
            archive.writestr("Payload/OpenSidecariOS.app/OpenSidecariOS", b"binary")
        self.assertRegex("\n".join(ec.ipa_problems(ipa)), r"Info\.plist: missing")

    def test_an_unpacked_app(self):
        app = Path(self.dir.name, "OpenSidecariOS.app")
        (app / "Frameworks" / "MeowTailnet.framework").mkdir(parents=True)
        (app / "Frameworks" / "MeowTailnet.framework" / "Info.plist").write_bytes(plist())
        (app / "Info.plist").write_bytes(plist())
        self.assertEqual(ec.app_problems(str(app)), [])
        (app / "Info.plist").write_bytes(plist(**{USES: True}))
        self.assertNotEqual(ec.app_problems(str(app)), [])

    def test_the_command_line_exits_nonzero_on_a_problem(self):
        good = make_ipa(self.dir.name, {})
        run = lambda *a: subprocess.run([sys.executable, "-I", str(SCRIPT), *a], capture_output=True, text=True)
        self.assertEqual(run("ipa", good).returncode, 0)
        bad = make_ipa(self.dir.name, {USES: True})
        result = run("ipa", bad)
        self.assertEqual(result.returncode, 1)
        self.assertIn("90592", result.stderr)
        self.assertEqual(run("nonsense", good).returncode, 2)
        self.assertEqual(run("fastfile", good).returncode, 2)  # the Fastfile check is check-fastlane-uploads.rb


class Repository(unittest.TestCase):
    """No release code answers export compliance on the owner's behalf."""

    ANSWERS = re.compile(r"usesNonExemptEncryption|uses_non_exempt_encryption|submission_information|"
                         r"export_compliance_uses_encryption|ITSAppUsesNonExemptEncryption:\s*(false|NO)\b")

    def test_no_release_code_answers_export_compliance(self):
        found = []
        for top in ("fastlane", "scripts/release", ".github", "project.yml"):
            path = ROOT / top
            files = [path] if path.is_file() else [p for p in path.rglob("*") if p.is_file()]
            for file in files:
                if file.suffix in (".md", ".png", ".jpg") or {"fixtures", "test"} & set(file.parts):
                    continue
                for number, line in enumerate(file.read_text(encoding="utf-8", errors="replace").split("\n"), 1):
                    if not line.lstrip().startswith("#") and self.ANSWERS.search(line):
                        found.append(f"{file.relative_to(ROOT)}:{number}: {line.strip()}")
        self.assertEqual(found, [])


if __name__ == "__main__":
    unittest.main()
