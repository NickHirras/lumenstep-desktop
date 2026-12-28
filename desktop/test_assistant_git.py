# SPDX-License-Identifier: GPL-2.0-or-later
"""Tests for Assistant's bounded, read-only Git repository summary."""
from __future__ import annotations

from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from assistant_git import (
    create_worktree, dispatch_worktree, inspect_repository, review_worktree_creation, worktree_choices,
)


def git(cwd: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(cwd), *args], check=True, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, text=True,
        env={"HOME": str(cwd.parent), "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1"},
    ).stdout.strip()


class WorktreeBrokerStub:
    def __init__(self, folder: Path, home: Path):
        self.home_dir = home
        self.lock_path = home / "locked"
        self._lock = threading.RLock()
        self._presentation_hidden = False
        self.allowed = True
        self.source = dict(id="source-thread", provider="claude", attached_folders=[str(folder)],
                           archived=False, cwd=str(folder))
        self.threads = [self.source]
        self.active_thread_id = self.source["id"]
        self.replies = []
        self.broadcasts = []

    def _git_folder_allowed(self, tid, path):
        return self.allowed and tid == self.source["id"] and path in self.source["attached_folders"]

    def _find_thread_locked(self, tid):
        return next((t for t in self.threads if t["id"] == tid), None)

    def _create_thread_locked(self, *, provider=None, scratch=False, tools=False, persist=True):
        item = dict(id=f"new-{len(self.threads)}", provider=provider, attached_folders=[],
                    messages=[], archived=False, mode="safe", cwd="/scratch")
        self.threads.insert(0, item)
        return item

    def _save_threads_locked(self):
        return True

    def _reply(self, conn, reply):
        self.replies.append(reply)

    def _broadcast_state(self, *, raise_window=False):
        self.broadcasts.append(raise_window)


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

    def test_worktree_choices_exclude_checked_out_branches(self):
        git(self.root, "branch", "ready")
        choices = worktree_choices(self.root)
        self.assertTrue(choices["ok"])
        by_name = {item["name"]: item for item in choices["branches"]}
        self.assertFalse(by_name["main"]["available"])
        self.assertTrue(by_name["ready"]["available"])
        self.assertEqual(choices["project_root"], str(self.root))

    def test_review_then_create_existing_branch_links_isolated_checkout(self):
        git(self.root, "branch", "feature")
        review = review_worktree_creation(self.root, "feature")
        self.assertTrue(review["ok"])
        self.assertEqual(review["project_root"], str(self.root))
        self.assertIn("may be shared", review["warning"])
        result = create_worktree(self.root, "feature", destination=review["path"],
                                 expected_head=review["head"])
        self.assertTrue(result["ok"])
        self.assertEqual(result["path"], review["path"])
        self.assertEqual(git(Path(result["path"]), "rev-parse", "--abbrev-ref", "HEAD"), "feature")
        self.assertEqual(git(self.root, "rev-parse", "--abbrev-ref", "HEAD"), "main")
        self.assertEqual(git(self.root, "status", "--porcelain"), "")

    def test_new_branch_requires_reviewed_destination_and_start(self):
        git(self.root, "branch", "start")
        review = review_worktree_creation(self.root, "topic/new", new_branch=True,
                                          start_branch="start")
        self.assertTrue(review["ok"])
        self.assertTrue(review["path"].endswith("project-topic-new"))
        stale = create_worktree(self.root, "topic/new", new_branch=True, start_branch="start",
                                destination=review["path"], expected_head="0" * 40)
        self.assertFalse(stale["ok"])
        result = create_worktree(self.root, "topic/new", new_branch=True, start_branch="start",
                                 destination=review["path"], expected_head=review["head"])
        self.assertTrue(result["ok"])
        self.assertEqual(git(Path(result["path"]), "rev-parse", "--abbrev-ref", "HEAD"), "topic/new")
        self.assertEqual(git(self.root, "rev-parse", "--abbrev-ref", "HEAD"), "main")

    def test_review_refuses_checked_out_branch_and_destination_collision(self):
        self.assertFalse(review_worktree_creation(self.root, "main")["ok"])
        git(self.root, "branch", "feature")
        (Path(self.temp.name) / "project-feature").mkdir()
        self.assertFalse(review_worktree_creation(self.root, "feature")["ok"])

    def test_broker_dispatch_creates_one_safe_thread_with_only_new_worktree(self):
        git(self.root, "branch", "feature")
        broker = WorktreeBrokerStub(self.root, Path(self.temp.name) / "home")
        broker.home_dir.mkdir()
        dispatch_worktree(broker, dict(op="worktree_review", thread_id="source-thread",
            path=str(self.root), branch="feature", new_branch=False, request=7))
        review = broker.replies[-1]
        self.assertEqual(review["op"], "worktree_review")
        self.assertEqual(review["path"], str(self.root))
        self.assertEqual(review["worktree_path"], str(self.root.with_name("project-feature")))
        create = dict(op="create_worktree", thread_id="source-thread", path=str(self.root),
            branch="feature", new_branch=False, start_branch="feature", destination=review["worktree_path"],
            expected_head=review["head"], review_id=review["review_id"])
        dispatch_worktree(broker, create)
        result = broker.replies[-1]
        self.assertEqual(result["op"], "worktree_created")
        self.assertTrue(result["ok"])
        new = broker._find_thread_locked(result["new_thread_id"])
        self.assertEqual(new["attached_folders"], [review["worktree_path"]])
        self.assertEqual(new["cwd"], review["worktree_path"])
        self.assertEqual(new["project_root"], str(self.root))
        self.assertEqual(new["worktree_branch"], "feature")
        self.assertEqual(new["mode"], "safe")
        self.assertEqual(broker.source["attached_folders"], [str(self.root)])
        self.assertEqual(broker.active_thread_id, new["id"])
        dispatch_worktree(broker, create)
        self.assertFalse(broker.replies[-1]["ok"])
        self.assertEqual(len(broker.threads), 2)

    def test_broker_rechecks_folder_access_after_git_creation(self):
        git(self.root, "branch", "feature")
        broker = WorktreeBrokerStub(self.root, Path(self.temp.name) / "home")
        broker.home_dir.mkdir()
        dispatch_worktree(broker, dict(op="worktree_review", thread_id="source-thread",
            path=str(self.root), branch="feature", request=2))
        review = broker.replies[-1]
        from assistant_git import create_worktree as actual_create

        def create_then_revoke(*args, **kwargs):
            result = actual_create(*args, **kwargs)
            broker.allowed = False
            return result

        request = dict(op="create_worktree", thread_id="source-thread", path=str(self.root),
            branch="feature", new_branch=False, start_branch="feature",
            destination=review["worktree_path"], expected_head=review["head"],
            review_id=review["review_id"])
        with patch("assistant_git.create_worktree", side_effect=create_then_revoke):
            dispatch_worktree(broker, request)
        self.assertFalse(broker.replies[-1]["ok"])
        self.assertIn("worktree was created but not attached", broker.replies[-1]["error"])
        self.assertEqual(len(broker.threads), 1)
        self.assertTrue(Path(review["worktree_path"]).is_dir())


if __name__ == "__main__":
    unittest.main()
