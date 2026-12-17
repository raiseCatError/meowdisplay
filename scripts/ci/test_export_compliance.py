"""Tests for export_compliance.py: python3 -m unittest discover -s scripts/ci -p 'test_*.py'"""
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import export_compliance as ec  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = Path(__file__).resolve().parent / "export_compliance.py"
FASTFILE = (ROOT / "fastlane" / "Fastfile").read_text(encoding="utf-8")
USES, CODE = ec.USES, ec.CODE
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


class InfoPlistKeys(unittest.TestCase):
    VALID = [{}, {USES: True, CODE: "1a2b3c4d-5e6f"}]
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
        "YES as a string": {USES: "YES", CODE: "1a2b"},
        "NO as a string": {USES: "NO"},
    }

    def test_valid_combinations(self):
        for keys in self.VALID:
            self.assertEqual(ec.info_problems({**APP, **keys}), [], keys)

    def test_invalid_combinations(self):
        for name, keys in self.INVALID.items():
            self.assertNotEqual(ec.info_problems({**APP, **keys}), [], name)

    def test_yes_without_a_code_names_the_upload_error(self):
        self.assertRegex("\n".join(ec.info_problems({USES: True})), r"90592.*Leave both keys out")

    def test_exempt_is_refused_as_exempt(self):
        self.assertRegex("\n".join(ec.info_problems({USES: False})), r"declares the app exempt")


class Bundles(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)

    def test_ipa_valid_combinations(self):
        for keys in InfoPlistKeys.VALID:
            self.assertEqual(ec.ipa_problems(make_ipa(self.dir.name, keys)), [], keys)

    def test_ipa_invalid_combinations(self):
        for name, keys in InfoPlistKeys.INVALID.items():
            self.assertNotEqual(ec.ipa_problems(make_ipa(self.dir.name, keys)), [], name)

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


class Fastlane(unittest.TestCase):
    def mutated(self, old, new, count=1):
        self.assertTrue(old in FASTFILE, f"the Fastfile no longer has {old!r}")
        return FASTFILE.replace(old, new, count)

    def assertCaught(self, text, pattern):
        self.assertRegex("\n".join(ec.fastfile_problems(text)), pattern)

    def test_the_real_fastfile_passes(self):
        self.assertEqual(ec.fastfile_problems(FASTFILE), [])

    def test_every_store_upload_is_checked(self):
        # The lanes that upload today; a new one is covered by the same rules.
        self.assertEqual(len(ec._calls(ec._code_lines(FASTFILE), "upload_to_testflight")), 2)
        self.assertEqual(len(ec._calls(ec._code_lines(FASTFILE), "upload_to_app_store")), 1)

    def test_options_that_could_answer_or_submit_are_refused(self):
        anchor = "      skip_waiting_for_build_processing: true\n    )\n  end\n\n  # Shared by both lanes"
        for option in ("uses_non_exempt_encryption: false", "uses_non_exempt_encryption: true", 'changelog: "x"',
                       "distribute_external: true", 'groups: ["QA"]', "distribute_only: true",
                       "update_build_info_on_upload: true", "localized_build_info: {}"):
            text = self.mutated(anchor, anchor.replace("true\n", f"true,\n      {option}\n", 1))
            self.assertCaught(text, rf"upload_to_testflight must not pass {option.split(':')[0]}")
        text = self.mutated("      run_precheck_before_submit: false\n",
                            "      run_precheck_before_submit: false,\n      submission_information: { export_compliance_uses_encryption: false }\n")
        self.assertCaught(text, r"upload_to_app_store must not pass submission_information")

    def test_waiting_for_processing_or_submitting_is_refused(self):
        self.assertCaught(self.mutated("skip_waiting_for_build_processing: true", "skip_waiting_for_build_processing: false"),
                          r"must pass skip_waiting_for_build_processing: true")
        without = re.sub(r",\n\s*skip_waiting_for_build_processing: true\n", "\n", FASTFILE, count=1)
        self.assertNotEqual(without, FASTFILE)
        self.assertCaught(without, r"must pass skip_waiting_for_build_processing: true")
        self.assertCaught(self.mutated("submit_for_review:          false", "submit_for_review:          true"),
                          r"must pass submit_for_review: false")

    def test_aliases_are_refused(self):
        for action in ("pilot", "testflight", "deliver", "appstore"):
            text = self.mutated("    check_export_compliance(ipa)\n    upload_to_testflight(",
                                f"    check_export_compliance(ipa)\n    {action}(ipa: ipa)\n    upload_to_testflight(")
            self.assertCaught(text, rf"{action} is not allowed")

    def test_the_ipa_is_checked_before_the_upload(self):
        self.assertCaught(self.mutated("    check_export_compliance(ipa)\n    upload_to_testflight(", "    upload_to_testflight("),
                          r"lane upload_verified_ipa: upload_to_testflight must check")
        self.assertCaught(self.mutated("    check_tailnet(ipa, platform: \"iphoneos\")\n    check_export_compliance(ipa)\n",
                                       "    check_tailnet(ipa, platform: \"iphoneos\")\n"),
                          r"lane build_app_store_ipa: must check")
        self.assertCaught(re.sub(r"^def check_export_compliance\b", "def other_check", FASTFILE, flags=re.M),
                          r"check_export_compliance is not defined")

    def test_a_commented_out_check_does_not_count(self):
        text = self.mutated("    check_export_compliance(ipa)\n    upload_to_testflight(", "    # check_export_compliance(ipa)\n    upload_to_testflight(")
        self.assertCaught(text, r"lane upload_verified_ipa: upload_to_testflight must check")

    def test_the_lanes_refuse_pilot_and_deliver_variables(self):
        self.assertIn("ENV.keys.grep(/\\A(PILOT|DELIVER)_/)", FASTFILE)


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
                if file.suffix in (".md", ".png", ".jpg") or "fixtures" in file.parts:
                    continue
                for number, line in enumerate(file.read_text(encoding="utf-8", errors="replace").split("\n"), 1):
                    if not line.lstrip().startswith("#") and self.ANSWERS.search(line):
                        found.append(f"{file.relative_to(ROOT)}:{number}: {line.strip()}")
        self.assertEqual(found, [])


if __name__ == "__main__":
    unittest.main()
