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
    _published_head, apply_worktree_action, auto_cleanup, create_worktree, dispatch_worktree,
    inspect_repository,
    review_worktree_action, review_worktree_creation, worktree_choices,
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
        self.auto_remove = True
        self.source = dict(id="source-thread", provider="claude", attached_folders=[str(folder)],
                           archived=False, cwd=str(folder))
        self.threads = [self.source]
        self.active_thread_id = self.source["id"]
        self.replies = []
        self.broadcasts = []

    def _git_folder_allowed(self, tid, path):
        thread = self._find_thread_locked(tid)
        return self.allowed and bool(thread and path in thread.get("attached_folders", ()))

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

    def _thread_busy_locked(self, thread):
        return False

    def _auto_remove_worktrees_enabled(self):
        return self.auto_remove

    def _worktree_removed(self, tid, path):
        thread = self._find_thread_locked(tid)
        thread["attached_folders"] = []
        thread["cwd"] = "/scratch"
        for key in ("project_root", "worktree_branch", "worktree_origin_thread_id"):
            thread.pop(key, None)


@unittest.skipUnless(Path('/usr/bin/git').is_file(), 'Git is optional on a desktop without developer tools')
class AssistantGitTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = (Path(self.temp.name) / "project").resolve()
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
        self.assertEqual(new["worktree_origin_thread_id"], "source-thread")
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

    def _linked_feature(self):
        git(self.root, "branch", "feature")
        linked = self.root.with_name("project-feature")
        git(self.root, "worktree", "add", "-q", str(linked), "feature")
        return linked

    def test_reviewed_merge_fast_forwards_original_and_keeps_worktree(self):
        linked = self._linked_feature()
        (linked / "feature.txt").write_text("feature\n")
        git(linked, "add", "feature.txt")
        git(linked, "commit", "-qm", "feature")
        review = review_worktree_action(self.root, linked, "feature", "merge")
        self.assertTrue(review["ok"], review)
        result = apply_worktree_action(self.root, linked, "feature", "merge",
            expected_head=review["head"], target_branch=review["target_branch"],
            target_head=review["target_head"], expected_kind=review["kind"])
        self.assertTrue(result["ok"], result)
        self.assertEqual(git(self.root, "rev-parse", "HEAD"), review["head"])
        self.assertTrue(linked.is_dir())

    def test_reviewed_conflict_free_merge_commit_and_conflicts_are_refused(self):
        linked = self._linked_feature()
        (linked / "feature.txt").write_text("feature\n")
        git(linked, "add", "feature.txt")
        git(linked, "commit", "-qm", "feature")
        (self.root / "main.txt").write_text("main\n")
        git(self.root, "add", "main.txt")
        git(self.root, "commit", "-qm", "main")
        review = review_worktree_action(self.root, linked, "feature", "merge")
        self.assertEqual(review["kind"], "merge-commit")
        result = apply_worktree_action(self.root, linked, "feature", "merge",
            expected_head=review["head"], target_branch=review["target_branch"],
            target_head=review["target_head"], expected_kind=review["kind"])
        self.assertTrue(result["ok"], result)
        self.assertEqual(git(self.root, "show", "-s", "--format=%P", "HEAD").count(" "), 1)

        other = self.root.with_name("project-conflict")
        git(self.root, "branch", "conflict")
        git(self.root, "worktree", "add", "-q", str(other), "conflict")
        (self.root / "tracked.txt").write_text("main side\n")
        git(self.root, "add", "tracked.txt"); git(self.root, "commit", "-qm", "main conflict")
        (other / "tracked.txt").write_text("branch side\n")
        git(other, "add", "tracked.txt"); git(other, "commit", "-qm", "branch conflict")
        self.assertFalse(review_worktree_action(self.root, other, "conflict", "merge")["ok"])

    def test_cleanup_requires_merged_clean_checkout_and_keeps_branch(self):
        linked = self._linked_feature()
        (linked / "feature.txt").write_text("feature\n")
        git(linked, "add", "feature.txt"); git(linked, "commit", "-qm", "feature")
        git(self.root, "merge", "--ff-only", "feature")
        (linked / "scratch.txt").write_text("untracked\n")
        self.assertFalse(review_worktree_action(self.root, linked, "feature", "cleanup")["ok"])
        (linked / "scratch.txt").unlink()
        review = review_worktree_action(self.root, linked, "feature", "cleanup")
        self.assertTrue(review["ok"], review)
        result = apply_worktree_action(self.root, linked, "feature", "cleanup",
            expected_head=review["head"], target_branch=review["target_branch"],
            target_head=review["target_head"], expected_kind=review["kind"])
        self.assertTrue(result["ok"], result)
        self.assertFalse(linked.exists())
        self.assertEqual(git(self.root, "branch", "--list", "feature"), "feature")

    def test_cleanup_preserves_ignored_content_by_refusing(self):
        linked = self._linked_feature()
        git(linked, "merge", "--ff-only", "feature")
        (linked / "ignored.tmp").write_text("keep\n")
        with (linked / ".gitignore").open("a") as f:
            f.write("ignored.tmp\n")
        self.assertFalse(review_worktree_action(self.root, linked, "feature", "cleanup")["ok"])
        self.assertTrue((linked / "ignored.tmp").exists())

    def test_merge_refuses_ignored_file_in_original_that_branch_would_add(self):
        linked = self._linked_feature()
        (linked / "incoming.txt").write_text("branch version\n")
        git(linked, "add", "incoming.txt"); git(linked, "commit", "-qm", "incoming")
        (self.root / ".gitignore").write_text("incoming.txt\n")
        (self.root / "incoming.txt").write_text("keep this ignored file\n")
        self.assertFalse(review_worktree_action(self.root, linked, "feature", "merge")["ok"])
        self.assertEqual((self.root / "incoming.txt").read_text(), "keep this ignored file\n")

    def _automatic_checkout(self):
        broker = WorktreeBrokerStub(self.root, Path(self.temp.name) / "home")
        broker.home_dir.mkdir()
        git(self.root, "remote", "add", "origin", "https://git.example.invalid/team/repo.git")
        dispatch_worktree(broker, dict(op="worktree_review", thread_id="source-thread",
            path=str(self.root), branch="feature", new_branch=True))
        review = broker.replies[-1]
        dispatch_worktree(broker, dict(op="create_worktree", thread_id="source-thread",
            path=str(self.root), branch="feature", new_branch=True, start_branch="main",
            destination=review["worktree_path"], expected_head=review["head"], review_id=review["review_id"]))
        result = broker.replies[-1]
        self.assertTrue(result["ok"], result)
        work = broker._find_thread_locked(result["new_thread_id"])
        work["messages"] = [dict(id="reply", role="assistant")]
        linked = Path(work["cwd"])
        git(linked, "commit", "--allow-empty", "-qm", "work")
        head = git(linked, "rev-parse", "HEAD")
        git(linked, "update-ref", "refs/remotes/origin/feature", head)
        git(linked, "branch", "--set-upstream-to=origin/feature")
        return broker, work, linked, head

    def test_remote_lookup_has_no_ambient_repo_config_credentials_or_prompt(self):
        url = "https://git.example.invalid/team/repo.git"
        ref = "refs/heads/feature"
        head = "a" * 40
        result = subprocess.CompletedProcess([], 0, stdout=f"{head}\t{ref}\n".encode())
        with patch("assistant_git.subprocess.run", return_value=result) as run:
            self.assertEqual(_published_head(url, ref), head)
        argv = run.call_args.args[0]
        opts = run.call_args.kwargs
        self.assertEqual(argv[-5:], ["--exit-code", "--refs", "--", url, ref])
        self.assertEqual(opts["env"]["GIT_ALLOW_PROTOCOL"], "https")
        self.assertEqual(opts["env"]["GIT_CONFIG_GLOBAL"], "/dev/null")
        self.assertEqual(opts["env"]["GIT_TERMINAL_PROMPT"], "0")
        self.assertEqual(opts["cwd"], opts["env"]["HOME"])
        self.assertEqual(opts["stdin"], subprocess.DEVNULL)

    def test_auto_cleanup_requires_live_upstream_and_preserves_branch(self):
        broker, work, linked, head = self._automatic_checkout()
        with patch("assistant_git._published_head", return_value="0" * 40) as upstream:
            self.assertFalse(auto_cleanup(broker, work["id"], "reply"))
            upstream.assert_called_once_with("https://git.example.invalid/team/repo.git", "refs/heads/feature")
        self.assertTrue(linked.is_dir())
        with patch("assistant_git._published_head", return_value=head):
            self.assertTrue(auto_cleanup(broker, work["id"], "reply"))
        self.assertFalse(linked.exists())
        self.assertEqual(git(self.root, "rev-parse", "feature"), head)
        self.assertEqual(work["messages"], [dict(id="reply", role="assistant")])
        self.assertEqual(work["cwd"], "/scratch")

    def test_github_ssh_uses_only_public_https_spelling(self):
        broker, work, linked, _ = self._automatic_checkout()
        with patch("assistant_git._published_head", return_value="") as upstream:
            for url in ("git@github.com:team/repo.git", "ssh://git@github.com/team/repo.git"):
                with self.subTest(url=url):
                    git(linked, "remote", "set-url", "origin", url)
                    self.assertFalse(auto_cleanup(broker, work["id"], "reply"))
                    upstream.assert_called_once_with("https://github.com/team/repo.git", "refs/heads/feature")
                    upstream.reset_mock()
            for url in ("git@custom-alias:team/repo.git", "ssh://someone@github.com/team/repo.git",
                        "ssh://git@github.com:443/team/repo.git", "ext::fake-helper"):
                with self.subTest(url=url):
                    git(linked, "remote", "set-url", "origin", url)
                    self.assertFalse(auto_cleanup(broker, work["id"], "reply"))
                    upstream.assert_not_called()
        self.assertTrue(linked.is_dir())

    def test_auto_cleanup_skips_when_disabled_shared_pinned_or_owner_is_missing(self):
        broker, work, linked, head = self._automatic_checkout()
        work_id = work["id"]
        with patch("assistant_git._published_head", return_value=head) as upstream:
            broker.auto_remove = False
            self.assertFalse(auto_cleanup(broker, work_id, "reply"))
            broker.auto_remove = True
            broker.threads.append(dict(id="other", attached_folders=[str(linked / "nested")]))
            self.assertFalse(auto_cleanup(broker, work_id, "reply"))
            broker.threads.pop()
            for key, value in (("favorite", True), ("schedule", {"enabled": True}),
                               ("queued", ["next"]), ("draft_text", "Follow-up")):
                with self.subTest(key=key), patch.dict(work, {key: value}):
                    self.assertFalse(auto_cleanup(broker, work_id, "reply"))
            self.assertFalse(auto_cleanup(broker, work_id, "earlier-reply"))
            ownership = work.pop("worktree_cleanup_identity")
            self.assertFalse(auto_cleanup(broker, work_id, "reply"))
            work["worktree_cleanup_identity"] = ownership
            admin = Path(git(linked, "rev-parse", "--absolute-git-dir"))
            (admin / "lumen-assistant-worktree").unlink()
            self.assertFalse(auto_cleanup(broker, work_id, "reply"))
            upstream.assert_not_called()
        self.assertTrue(linked.is_dir())

    def test_auto_cleanup_refuses_git_lock_ignored_files_and_hidden_index_edits(self):
        broker, work, linked, head = self._automatic_checkout()
        with patch("assistant_git._published_head", return_value=head) as upstream:
            git(self.root, "worktree", "lock", str(linked))
            self.assertFalse(auto_cleanup(broker, work["id"], "reply"))
            git(self.root, "worktree", "unlock", str(linked))
            (self.root / ".git" / "info" / "exclude").write_text("ignored.tmp\n")
            ignored = linked / "ignored.tmp"
            ignored.write_text("keep")
            self.assertFalse(auto_cleanup(broker, work["id"], "reply"))
            self.assertEqual(ignored.read_text(), "keep")
            ignored.unlink()
            git(linked, "update-index", "--assume-unchanged", "tracked.txt")
            (linked / "tracked.txt").write_text("keep hidden change")
            self.assertFalse(auto_cleanup(broker, work["id"], "reply"))
            upstream.assert_not_called()
        self.assertTrue(linked.is_dir())

    def test_auto_cleanup_rechecks_checkout_and_chat_after_remote_lookup(self):
        broker, work, linked, head = self._automatic_checkout()

        def edit_checkout(*args):
            (linked / "tracked.txt").write_text("late edit")
            return head

        with patch("assistant_git._published_head", side_effect=edit_checkout):
            self.assertFalse(auto_cleanup(broker, work["id"], "reply"))
        git(linked, "restore", "tracked.txt")

        def change_turn(*args):
            work["messages"].append(dict(id="new-reply", role="assistant"))
            return head

        with patch("assistant_git._published_head", side_effect=change_turn):
            self.assertFalse(auto_cleanup(broker, work["id"], "reply"))
        self.assertTrue(linked.is_dir())

    def test_cleanup_loses_approval_if_access_changes_during_git_checks(self):
        import assistant_git
        linked = self._linked_feature()
        broker = WorktreeBrokerStub(self.root, Path(self.temp.name) / 'home')
        broker.threads.append(dict(id='work', attached_folders=[str(linked)], cwd=str(linked),
                                   project_root=str(self.root), worktree_branch='feature',
                                   worktree_origin_thread_id='source-thread'))
        base = dict(thread_id='work', path=str(linked), action='cleanup')
        dispatch_worktree(broker, dict(base, op='worktree_action_review'))
        review = broker.replies[-1]
        self.assertTrue(review['ok'], review)
        check = assistant_git._worktree_action_snapshot
        def revoke(*args):
            result = check(*args)
            broker.allowed = False
            return result
        with patch.object(assistant_git, '_worktree_action_snapshot', side_effect=revoke):
            dispatch_worktree(broker, dict(base, op='worktree_action_apply', review_id=review['review_id'],
                expected_head=review['head'], target_branch=review['target_branch'],
                target_head=review['target_head'], kind=review['kind']))
        self.assertFalse(broker.replies[-1]['ok'])
        self.assertTrue(linked.is_dir())

    def test_broker_reviewed_cleanup_rechecks_origin_and_resets_thread(self):
        linked = self._linked_feature()
        (linked / "feature.txt").write_text("feature\n")
        git(linked, "add", "feature.txt"); git(linked, "commit", "-qm", "feature")
        git(self.root, "merge", "--ff-only", "feature")
        broker = WorktreeBrokerStub(self.root, Path(self.temp.name) / "home")
        broker.home_dir.mkdir()
        work = dict(id="work-thread", attached_folders=[str(linked)], cwd=str(linked),
                    project_root=str(self.root), worktree_branch="feature",
                    worktree_origin_thread_id="source-thread", archived=False)
        broker.threads.append(work)
        dispatch_worktree(broker, dict(op="worktree_action_review", thread_id="work-thread",
            path=str(linked), action="cleanup", request=4))
        review = broker.replies[-1]
        self.assertEqual(review["op"], "worktree_action_review")
        self.assertTrue(review["ok"], review)
        dispatch_worktree(broker, dict(op="worktree_action_apply", thread_id="work-thread",
            path=str(linked), action="cleanup", review_id=review["review_id"],
            expected_head=review["head"], target_branch=review["target_branch"],
            target_head=review["target_head"], kind=review["kind"]))
        result = broker.replies[-1]
        self.assertEqual(result["op"], "worktree_action_applied")
        self.assertTrue(result["ok"], result)
        self.assertEqual(work["attached_folders"], [])
        self.assertEqual(work["cwd"], "/scratch")


if __name__ == "__main__":
    unittest.main()
