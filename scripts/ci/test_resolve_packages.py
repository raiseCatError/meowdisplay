"""resolve-packages.sh retries failed downloads and nothing else."""
import os
import pathlib
import subprocess
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).with_name("resolve-packages.sh")


class ResolvePackagesTests(unittest.TestCase):
    def run_script(self, message, failures):
        """A fake xcodebuild that prints `message` and fails `failures` times."""
        with tempfile.TemporaryDirectory() as tmp:
            calls = pathlib.Path(tmp, "calls")
            fake = pathlib.Path(tmp, "xcodebuild")
            fake.write_text(
                "#!/bin/sh\n"
                f'echo x >> "{calls}"\n'
                f'if [ "$(wc -l < "{calls}")" -le {failures} ]; then\n'
                f"  cat <<'MSG'\n{message}\nMSG\n  exit 74\nfi\n")
            fake.chmod(0o755)
            env = dict(os.environ, PATH=f"{tmp}:{os.environ['PATH']}", RESOLVE_DELAY_SECONDS="0")
            result = subprocess.run(["bash", str(SCRIPT), tmp, "OpenSidecarMac"],
                                    env=env, capture_output=True, text=True)
            return result.returncode, len(calls.read_text().splitlines())

    BAD_GATEWAY = ("failed downloading 'https://github.com/x/Sparkle.zip' which is required by "
                   "binary target 'Sparkle': badResponseStatusCode(502)")

    def test_success_runs_once(self):
        self.assertEqual(self.run_script("", 0), (0, 1))

    def test_a_bad_gateway_is_retried(self):
        self.assertEqual(self.run_script(self.BAD_GATEWAY, 2), (0, 3))

    def test_a_lasting_outage_still_fails(self):
        self.assertEqual(self.run_script(self.BAD_GATEWAY, 99), (1, 4))

    def test_a_checksum_mismatch_is_never_retried(self):
        message = ("failed downloading 'https://github.com/x/Sparkle.zip': checksum of downloaded "
                   "artifact does not match checksum specified by the manifest")
        self.assertEqual(self.run_script(message, 99), (1, 1))

    def test_a_missing_artifact_is_never_retried(self):
        self.assertEqual(self.run_script(self.BAD_GATEWAY.replace("502", "404"), 99), (1, 1))

    def test_an_unrelated_failure_is_never_retried(self):
        self.assertEqual(self.run_script("error: no such scheme", 99), (1, 1))


if __name__ == "__main__":
    unittest.main()
