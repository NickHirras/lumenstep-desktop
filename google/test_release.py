# SPDX-License-Identifier: GPL-2.0-or-later
"""No live accounts or GitHub calls. Run as the packaging user."""
import json
import runpy
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

SCRIPT = Path(__file__).with_name("release-client.py")


class ReleaseTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "input"
        self.fields = dict(project_id="lumenstep-desktop",
                           client_id="374939789147-fixture.apps.googleusercontent.com",
                           client_secret="synthetic" * 3, refresh_token="never-package-me")
        self.write()

    def write(self):
        self.path.write_text(json.dumps({"installed": self.fields}))
        self.path.chmod(0o600)

    def package(self):
        return subprocess.run([sys.executable, "-I", str(SCRIPT), "package", str(self.path)],
                              capture_output=True, text=True)

    def test_allowlist(self):
        result = self.package()
        self.assertEqual(result.returncode, 0)
        self.assertEqual(set(json.loads(result.stdout)["installed"]),
                         {"project_id", "client_id", "client_secret"})
        self.assertNotIn("never-package-me", result.stdout + result.stderr)

    def test_rejection(self):
        self.path.chmod(0o644)
        self.assertNotEqual(self.package().returncode, 0)
        self.fields["project_id"] = "other"
        self.write()
        self.assertNotEqual(self.package().returncode, 0)
        self.path.write_text('{"type":"service_account","private_key":"never-package-me"}')
        result = self.package()
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(result.stdout)
        self.assertNotIn("never-package-me", result.stderr)

    def test_upload_only_over_stdin(self):
        with patch.object(sys, "argv", [str(SCRIPT), "upload", str(self.path)]), \
                patch.object(subprocess, "run") as gh:
            runpy.run_path(str(SCRIPT), run_name="__main__")
            argv = gh.call_args.args[0]
            self.assertEqual(argv[:4], ["gh", "secret", "set", "GOOGLE_DESKTOP_CLIENT_JSON"])
            self.assertEqual(argv[-2:], ["--env", "google-release"])
            self.assertNotIn(self.fields["client_secret"], str(argv))
            self.assertNotIn("never-package-me", gh.call_args.kwargs["input"])


if __name__ == "__main__":
    unittest.main()
