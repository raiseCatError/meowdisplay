"""install-xcodegen.sh installs only the pinned archive, and nothing on any mismatch."""
import hashlib
import os
import pathlib
import subprocess
import tempfile
import unittest
import zipfile

SCRIPT = pathlib.Path(__file__).with_name("install-xcodegen.sh")
PINS = pathlib.Path(__file__).with_name("xcodegen.env")


class InstallXcodeGenTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = pathlib.Path(self.tmp.name)
        self.runner = self.dir / "runner"
        self.runner.mkdir()

    def tearDown(self):
        self.tmp.cleanup()

    def archive(self, version="9.8.7", path="xcodegen/bin/xcodegen", executable=True, status=0):
        """A stand-in release archive whose xcodegen prints `version`."""
        zpath = self.dir / "xcodegen.zip"
        with zipfile.ZipFile(zpath, "w") as z:
            info = zipfile.ZipInfo(path)
            info.external_attr = ((0o755 if executable else 0o644) | 0o100000) << 16
            z.writestr(info, f'#!/bin/sh\necho "Version: {version}"\nexit {status}\n')
            z.writestr("xcodegen/share/xcodegen/SettingPresets/base.yml", "")
        return zpath

    def install(self, zpath, version="9.8.7", digest=None):
        digest = digest or hashlib.sha256(zpath.read_bytes()).hexdigest()
        pins = self.dir / "pins.env"
        pins.write_text(f"XCODEGEN_VERSION={version}\nXCODEGEN_URL=file://{zpath}\n"
                        f"XCODEGEN_SHA256={digest}\n")
        github_path = self.dir / "github_path"
        github_path.write_text("")
        env = dict(os.environ, RUNNER_TEMP=str(self.runner), GITHUB_PATH=str(github_path))
        result = subprocess.run(["bash", str(SCRIPT), str(pins)], env=env, capture_output=True, text=True)
        return result, github_path.read_text().splitlines()

    def installed(self):
        return sorted(p.name for p in self.runner.iterdir())

    def test_the_pinned_archive_is_installed_and_put_on_path(self):
        result, path = self.install(self.archive())
        self.assertEqual(result.returncode, 0, result.stderr)
        exe = pathlib.Path(result.stdout.strip())
        self.assertEqual(exe, self.runner / "xcodegen-9.8.7/bin/xcodegen")
        self.assertEqual(subprocess.run([exe, "--version"], capture_output=True, text=True).stdout,
                         "Version: 9.8.7\n")
        self.assertTrue((self.runner / "xcodegen-9.8.7/share/xcodegen/SettingPresets").is_dir())
        self.assertEqual(path, [str(self.runner / "xcodegen-9.8.7/bin")])
        self.assertEqual(self.installed(), ["xcodegen-9.8.7"])

    def assert_refused(self, result, path, message):
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(message, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertEqual(path, [])
        self.assertEqual(self.installed(), [], "something was installed or left behind")

    def test_a_changed_archive_is_refused(self):
        zpath = self.archive()
        result, path = self.install(zpath, digest=hashlib.sha256(b"the reviewed archive").hexdigest())
        self.assert_refused(result, path, "does not match the pinned SHA-256")

    def test_an_archive_reporting_another_version_is_refused(self):
        result, path = self.install(self.archive(version="9.8.8"))
        self.assert_refused(result, path, "not Version: 9.8.7")

    def test_a_version_command_that_fails_is_refused(self):
        result, path = self.install(self.archive(status=3))
        self.assert_refused(result, path, "exit status 3")

    def test_an_archive_without_the_executable_is_refused(self):
        result, path = self.install(self.archive(path="bin/xcodegen"))
        self.assert_refused(result, path, "has no xcodegen/bin/xcodegen")
        result, path = self.install(self.archive(executable=False))
        self.assert_refused(result, path, "has no xcodegen/bin/xcodegen")

    def test_incomplete_pins_are_refused(self):
        result, path = self.install(self.archive(), digest="not-a-digest")
        self.assert_refused(result, path, "must set XCODEGEN_VERSION")

    def test_the_repository_pins_an_https_release_by_digest(self):
        pins = dict(line.split("=", 1) for line in PINS.read_text().splitlines()
                    if line and not line.startswith("#"))
        self.assertRegex(pins["XCODEGEN_VERSION"], r"^\d+\.\d+\.\d+$")
        self.assertEqual(pins["XCODEGEN_URL"], "https://github.com/yonaskolb/XcodeGen/releases/download/"
                                               f"{pins['XCODEGEN_VERSION']}/xcodegen.zip")
        self.assertRegex(pins["XCODEGEN_SHA256"], r"^[0-9a-f]{64}$")


if __name__ == "__main__":
    unittest.main()
