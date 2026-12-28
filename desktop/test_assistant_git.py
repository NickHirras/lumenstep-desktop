# SPDX-License-Identifier: GPL-2.0-or-later
"""Tests for Assistant's bounded, read-only Git repository summary."""
from __future__ import annotations

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from assistant_git import inspect_repository


def git(cwd: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(cwd), *args], check=True, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, text=True,
        env={"HOME": str(cwd.parent), "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1"},
    ).stdout.strip()


@unittest.skipUnless(Path('/usr/bin/git').is_file(), 'Git is optional on a desktop without developer tools')
class AssistantGitTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name) / "project"
        self.root.mkdir()
        git(self.root, "init", "-q", "-b", "main")
        git(self.root, "config", "user.name", "Assistant Test")
        git(self.root, "config", "user.email", "assistant-test@example.invalid")
        (self.root / "tracked.txt").write_text("committed\n")
        git(self.root, "add", "tracked.txt")
        git(self.root, "commit", "-qm", "initial")

    def tearDown(self):
        self.temp.cleanup()

    def test_clean_repository_has_branch_and_counts(self):
        info = inspect_repository(self.root)
        self.assertTrue(info["ok"])
        self.assertEqual(info["branch"], "main")
        self.assertFalse(info["detached"])
        self.assertIsNone(info["head"])
        self.assertEqual(info["changed"], {
            "staged": 0, "modified": 0, "untracked": 0, "conflicts": 0,
        })
        self.assertEqual(info["worktrees"], [{
            "current": True, "branch": "main", "detached": False, "locked": False,
        }])

    def test_unstaged_edit_and_unborn_branch(self):
        (self.root / "tracked.txt").write_text("updated\n")
        self.assertEqual(inspect_repository(self.root)["changed"]["modified"], 1)
        fresh = self.root / "fresh"
        fresh.mkdir()
        git(fresh, "init", "-q", "-b", "new")
        self.assertEqual(inspect_repository(fresh)["branch"], "new")

    def test_staged_deleted_and_untracked_counts(self):
        (self.root / "tracked.txt").write_text("staged\n")
        git(self.root, "add", "tracked.txt")
        (self.root / "another.txt").write_text("untracked\n")
        (self.root / "gone.txt").write_text("delete me\n")
        git(self.root, "add", "gone.txt")
        git(self.root, "commit", "-qm", "second")
        (self.root / "tracked.txt").write_text("staged after commit\n")
        git(self.root, "add", "tracked.txt")
        (self.root / "gone.txt").unlink()
        (self.root / "new.txt").write_text("new\n")
        info = inspect_repository(self.root)
        self.assertTrue(info["ok"])
        self.assertEqual(info["changed"]["staged"], 1)
        self.assertEqual(info["changed"]["modified"], 1)
        self.assertEqual(info["changed"]["untracked"], 2)
        self.assertEqual(info["changed"]["conflicts"], 0)

    def test_linked_worktree_paths_are_not_returned(self):
        linked = Path(self.temp.name) / "linked-secret-location"
        git(self.root, "worktree", "add", "-qb", "feature", str(linked))
        git(self.root, "worktree", "lock", str(linked), "--reason", "test")
        info = inspect_repository(self.root)
        self.assertTrue(info["ok"])
        self.assertEqual(len(info["worktrees"]), 2)
        self.assertTrue(any(item["current"] and item["branch"] == "main" for item in info["worktrees"]))
        self.assertTrue(any(not item["current"] and item["branch"] == "feature" and item["locked"] for item in info["worktrees"]))
        self.assertNotIn(str(linked), repr(info))

    def test_linked_checkout_is_current_and_upstream_is_local(self):
        git(self.root, "branch", "base")
        git(self.root, "branch", "--set-upstream-to=base")
        git(self.root, "commit", "--allow-empty", "-qm", "local change")
        self.assertEqual(inspect_repository(self.root)["upstream"], dict(ahead=1, behind=0))
        linked = Path(self.temp.name) / "édition with spaces"
        git(self.root, "worktree", "add", "-qb", "test+case", str(linked))
        info = inspect_repository(linked)
        self.assertEqual([w["branch"] for w in info["worktrees"] if w["current"]], ["test+case"])
        self.assertNotIn(str(linked), repr(info))

    def test_detached_head_is_abbreviated(self):
        git(self.root, "checkout", "-q", "--detach", "HEAD")
        info = inspect_repository(self.root)
        self.assertTrue(info["ok"])
        self.assertTrue(info["detached"])
        self.assertEqual(info["head"], git(self.root, "rev-parse", "--short=12", "HEAD"))

    def test_malicious_fsmonitor_and_filter_are_not_run(self):
        marker = Path(self.temp.name) / "executed"
        script = Path(self.temp.name) / "evil-filter"
        script.write_text(f"#!/bin/sh\nprintf x > '{marker}'\ncat\n")
        script.chmod(0o700)
        git(self.root, "config", "core.fsmonitor", str(script))
        git(self.root, "config", "filter.evil.clean", str(script))
        git(self.root, "config", "filter.evil.smudge", str(script))
        git(self.root, "config", "filter.evil.required", "true")
        (self.root / ".gitattributes").write_text("tracked.txt filter=evil\n")
        (self.root / "tracked.txt").write_text("changed\n")
        info = inspect_repository(self.root)
        self.assertFalse(info["ok"])
        self.assertFalse(marker.exists())

    def test_non_root_and_non_repository_fail_without_path_disclosure(self):
        info = inspect_repository(self.root / "tracked.txt")
        self.assertFalse(info["ok"])
        self.assertNotIn(str(self.root), repr(info))
        missing = inspect_repository(Path(self.temp.name) / "missing-private-path")
        self.assertFalse(missing["ok"])
        self.assertNotIn("missing-private-path", repr(missing))

    def test_symlinked_root_is_refused(self):
        alias = Path(self.temp.name) / "project-alias"
        alias.symlink_to(self.root, target_is_directory=True)
        info = inspect_repository(alias)
        self.assertFalse(info["ok"])
        self.assertNotIn(str(self.root), repr(info))


if __name__ == "__main__":
    unittest.main()
