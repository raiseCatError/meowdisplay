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

    def test_an_interrupted_git_clone_is_retried(self):
        message = ("error: RPC failed; curl 92 HTTP/2 stream 0 was not closed cleanly\n"
                   "fatal: early EOF\nfatal: fetch-pack: invalid index-pack output")
        self.assertEqual(self.run_script(message, 1), (0, 2))

    def test_a_git_server_error_is_retried(self):
        message = "fatal: unable to access 'https://github.com/x/y.git/': The requested URL returned error: 503"
        self.assertEqual(self.run_script(message, 1), (0, 2))

    def test_permanent_client_errors_are_never_retried_in_either_format(self):
        swiftpm = self.BAD_GATEWAY.replace("502", "451")
        git = "fatal: unable to access 'https://github.com/x/y.git/': The requested URL returned error: 403"
        self.assertEqual(self.run_script(swiftpm, 99), (1, 1))
        self.assertEqual(self.run_script(git, 99), (1, 1))

    def test_too_many_requests_is_retried_in_either_format(self):
        git = "fatal: unable to access 'https://github.com/x/y.git/': The requested URL returned error: 429"
        self.assertEqual(self.run_script(self.BAD_GATEWAY.replace("502", "429"), 1), (0, 2))
        self.assertEqual(self.run_script(git, 1), (0, 2))

    def test_generic_download_and_access_errors_without_a_transient_cause_are_never_retried(self):
        disk = "failed downloading 'https://github.com/x/Sparkle.zip': No space left on device"
        cert = "fatal: unable to access 'https://github.com/x/y.git/': SSL certificate problem: unable to get local issuer certificate"
        self.assertEqual(self.run_script(disk, 99), (1, 1))
        self.assertEqual(self.run_script(cert, 99), (1, 1))

    def test_a_swiftpm_dns_failure_is_retried(self):
        message = ("failed downloading 'https://github.com/x/Sparkle.zip' which is required by binary target "
                   "'Sparkle': A server with the specified hostname could not be found.")
        self.assertEqual(self.run_script(message, 1), (0, 2))

    def test_a_git_local_write_failure_is_never_retried(self):
        message = "error: RPC failed; curl 23 Failure writing output to destination\nfatal: early EOF"
        # curl 23 is a local write failure; the early EOF that follows it must not make it retryable
        self.assertEqual(self.run_script("error: RPC failed; curl 23 Failure writing output to destination", 99), (1, 1))

    def test_an_unrelated_failure_is_never_retried(self):
        self.assertEqual(self.run_script("error: no such scheme", 99), (1, 1))


if __name__ == "__main__":
    unittest.main()
