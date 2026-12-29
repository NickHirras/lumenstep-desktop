# SPDX-License-Identifier: GPL-2.0-or-later
"""Turn checkpoints: snapshots, unified diffs, revert and their Assistant broker commands."""
from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import assistant_broker
from assistant_broker import AssistantBroker
import assistant_checkpoints as checkpoints
from assistant_checkpoints import DELETED, TurnCheckpoints, unified_diff


def mode(path: Path) -> int:
    return stat.S_IMODE(path.stat().st_mode)


class CheckpointCase(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve() / 'home'
        self.runtime = self.home.parent / 'run'
        self.project = self.home / 'Projects/app'
        for folder in (self.project, self.runtime):
            folder.mkdir(parents=True)
        self.enterContext(patch.dict(os.environ, {'HOME': str(self.home), 'LUMEN_ASSISTANT_TEST': '1'}))
        os.environ.pop('XDG_STATE_HOME', None)
        self.store = TurnCheckpoints(home_dir=self.home, runtime_dir=self.runtime, personal=True)

    def write(self, name: str, text: str | bytes) -> Path:
        path = self.project / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(text if isinstance(text, bytes) else text.encode('utf-8'))
        return path

    def git(self, *args: str) -> str:
        return subprocess.run(
            ['git', '-C', str(self.project), '-c', 'user.name=T', '-c', 'user.email=t@example.invalid', *args],
            check=True, capture_output=True, text=True).stdout

    def tree(self) -> dict:
        return {str(p.relative_to(self.project)): p.read_bytes()
                for p in sorted(self.project.rglob('*')) if p.is_file() and '.git' not in p.parts}

    def turn(self, change, turn_id: str = 'm-1', store=None) -> dict | None:
        store = store or self.store
        store.begin('t-1', turn_id, [self.project])
        change()
        return store.finish('t-1', turn_id)


class DiffTests(unittest.TestCase):
    def test_counts_line_numbers_and_headers(self):
        old = ''.join(f'line {n}\n' for n in range(1, 21))
        new = old.replace('line 10\n', 'line ten\nline ten and a half\n').replace('line 18\n', '')
        made = unified_diff('src/a.txt', old, new)
        self.assertEqual((made['added_lines'], made['removed_lines'], made['first_changed_line']), (2, 2, 10))
        self.assertEqual(new.split('\n')[made['first_changed_line'] - 1], 'line ten')
        self.assertIn('--- a/src/a.txt\n+++ b/src/a.txt\n@@ -7,7 +7,8 @@\n line 7\n line 8\n line 9\n-line 10\n+line ten\n',
                      made['diff'])
        self.assertEqual(unified_diff('n', None, 'a\nb\n')['first_changed_line'], 1)
        # Removing the end of a file points at its last remaining line.
        self.assertEqual(unified_diff('n', 'a\nb\nc\n', 'a\n')['first_changed_line'], 1)
        self.assertEqual(unified_diff('n', 'a\n', None)['removed_lines'], 1)

    @unittest.skipUnless(shutil.which('git'), 'needs git')
    def test_patch_applies_with_unusual_names_and_endings(self):
        cases = {
            'with space.txt': ('a\nb', 'a\nc'), 'no-newline.txt': ('a\nb', 'a\nb\n'), 'tab\there "q".txt': ('x\n', 'y\n'),
            'new.sh': (None, '#!/bin/sh\n'), 'gone.txt': ('bye\n', None), 'empty.txt': (None, ''),
            'crlf.txt': ('a\r\nb\r\n', 'a\r\nB\r\n'), 'odd.txt': ('a\fb\u2028c\n1\n', 'a\fb\u2028c\n2\n'), 'é.txt': ('ü\n', 'û\n'),
        }
        for coarse in (False, True):
            with tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                for name, (old, _new) in cases.items():
                    if old is not None:
                        (root / name).write_bytes(old.encode())
                patch_text = ''.join(unified_diff(n, a, b, coarse=coarse)['diff'] for n, (a, b) in cases.items())
                subprocess.run(['git', 'apply', '-'], cwd=root, input=patch_text.encode(), check=True)
                for name, (_old, new) in cases.items():
                    self.assertEqual((root / name).read_bytes().decode() if (root / name).exists() else None, new, name)

    def test_long_diffs_are_cut_with_a_note(self):
        whole = unified_diff('big.txt', None, 'x\n' * 5000)['diff']
        shown = checkpoints._clip_diff(whole, 1 << 20)
        self.assertEqual(shown.count('\n'), checkpoints.MAX_DIFF_LINES + 1)
        self.assertIn('… 4845 more lines not shown', shown)


class StoreTests(CheckpointCase):
    def test_plain_folder_modify_add_delete_and_revert(self):
        script = self.write('run.sh', 'echo one\n')
        script.chmod(0o750)
        self.write('notes/old.md', 'alpha\nbeta\n')
        self.write('same.txt', 'same\n')
        self.write('logo.bin', b'\0\1\2')
        before = self.tree()

        def change():
            self.write('run.sh', 'echo one\necho two\n').chmod(0o644)
            shutil.rmtree(self.project / 'notes')
            self.write('fresh/new.py', 'print(1)\nprint(2)\n')
            self.write('logo.bin', b'\0\3')
            os.utime(self.project / 'same.txt')
        saved = self.turn(change)
        self.assertEqual({f['rel_path']: (f['status'], f['added_lines'], f['removed_lines']) for f in saved['files']}, {
            'run.sh': ('modified', 1, 0), 'notes/old.md': ('deleted', 0, 2), 'fresh/new.py': ('added', 2, 0),
            'logo.bin': ('modified', 0, 0)})
        self.assertEqual((saved['files_changed'], saved['added_lines'], saved['removed_lines'], saved['git_detected'],
                          saved['reverted'], saved['can_revert']), (4, 3, 2, False, False, True))
        files = {f['rel_path']: f for f in saved['files']}
        self.assertEqual(files['notes/old.md']['post_turn_sha256'], DELETED)
        self.assertEqual((files['run.sh']['first_changed_line'], files['fresh/new.py']['first_changed_line']), (2, 1))
        self.assertTrue(files['logo.bin']['binary'])
        self.assertIn('+echo two\n', saved['patch'])
        self.assertIn('Binary files a/logo.bin and b/logo.bin differ', saved['patch'])
        json.dumps(saved, ensure_ascii=False).encode('utf-8')

        after = self.tree()
        review = self.store.check('t-1', 'm-1')
        self.assertEqual((review['can_revert'], review['external_edits'], review['unrevertable']), (True, [], []))
        self.assertEqual(self.tree(), after)
        result = self.store.revert('t-1', 'm-1')
        self.assertEqual((result['ok'], result['files_restored']), (True, 4))
        self.assertEqual(self.tree(), before)
        self.assertEqual(mode(script), 0o750)
        self.assertTrue((self.project / 'fresh').is_dir())  # folders stay
        self.assertEqual(list(self.project.rglob('.lumen-revert-*')), [])

    def test_no_changes_leave_nothing_behind(self):
        self.write('a.txt', 'a\n')
        self.assertIsNone(self.turn(lambda: None))
        self.assertIsNone(self.turn(lambda: self.write('a.txt', 'a\n')))
        self.assertEqual(list((self.store.root / 't-1').iterdir()), [])

    def test_copies_are_private(self):
        self.write('a.txt', 'a\n').chmod(0o666)
        old = os.umask(0)
        self.addCleanup(os.umask, old)
        self.store.begin('t-1', 'm-1', [self.project])
        self.assertEqual(self.store.root, self.home / '.local/state/lumenstep/assistant-checkpoints')
        folder = self.store.root / 't-1/m-1'
        self.assertEqual([mode(p) for p in (self.store.root, folder.parent, folder)], [0o700] * 3)
        self.assertEqual([mode(p) for p in folder.iterdir()], [0o600])
        self.write('a.txt', 'b\n')
        self.store.finish('t-1', 'm-1')
        self.assertEqual({mode(p) for p in folder.iterdir()}, {0o600})
        preview = TurnCheckpoints(home_dir=self.home, runtime_dir=self.runtime, personal=False)
        self.assertEqual(preview.root, self.runtime / 'lumen-assistant-checkpoints')
        for bad in ('../x', '', 'a/b', '.'):
            with self.assertRaises(ValueError):
                self.store.begin(bad, 'm-1', [])

    def test_links_are_never_followed(self):
        outside = self.home / 'outside.txt'
        outside.write_text('secret\n')
        (self.project / 'link.txt').symlink_to(outside)
        self.write('sub/a.txt', 'one\n')
        (self.project / 'linked-dir').symlink_to(self.home)

        def change():
            outside.write_text('changed\n')
            self.write('sub/a.txt', 'two\n')
        saved = self.turn(change)
        self.assertEqual([f['rel_path'] for f in saved['files']], ['sub/a.txt'])
        self.assertNotIn('secret', ''.join(p.read_text() for p in (self.store.root / 't-1/m-1').iterdir()))

        # A folder swapped for a link after the turn must not redirect the write.
        elsewhere = self.home / 'elsewhere'
        elsewhere.mkdir()
        (elsewhere / 'a.txt').write_text('two\n')
        shutil.rmtree(self.project / 'sub')
        (self.project / 'sub').symlink_to(elsewhere)
        self.assertEqual(self.store.check('t-1', 'm-1')['unrevertable'], ['sub/a.txt'])
        self.assertFalse(self.store.revert('t-1', 'm-1', allow_overwrite_external=True)['ok'])
        self.assertEqual((elsewhere / 'a.txt').read_text(), 'two\n')

        # So must a file swapped for a link, even when the user accepts losing edits.
        (self.project / 'sub').unlink()
        (self.project / 'sub').mkdir()
        (self.project / 'sub/a.txt').symlink_to(outside)
        self.assertFalse(self.store.revert('t-1', 'm-1', allow_overwrite_external=True)['ok'])
        self.assertEqual(outside.read_text(), 'changed\n')

    def test_file_replaced_by_a_link_during_the_turn(self):
        target = self.write('a.txt', 'one\n')

        def change():
            target.unlink()
            target.symlink_to('/etc/hostname')
        saved = self.turn(change)
        self.assertEqual((saved['files'][0]['can_revert'], saved['files'][0]['diff']), (False, ''))
        self.assertFalse(self.store.revert('t-1', 'm-1')['ok'])

    def test_credentials_are_never_touched(self):
        secrets = [self.home / '.ssh/config', self.home / '.gnupg/x', self.home / '.local/share/keyrings/k',
                   self.home / '.password-store/p.gpg', self.home / '.codex/auth.json', self.home / '.claude/settings.json',
                   self.home / '.copilot/config.json',
                   self.project / '.env', self.project / '.env.local', self.project / '.aws/credentials',
                   self.project / 'deploy/id_ed25519', self.project / '.npmrc', self.project / '.kube/config']
        for path in secrets:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text('TOKEN-BEFORE\n')
        self.write('ok.txt', 'ok\n')
        roots = [self.home, self.project, *{p.parent for p in secrets[:7]}]  # attached directly as well
        self.store.begin('t-1', 'm-1', roots)
        for path in secrets:
            path.write_text('TOKEN-AFTER\n')
        (self.project / '.env.new').write_text('TOKEN-NEW\n')
        self.write('ok.txt', 'okay\n')
        saved = self.store.finish('t-1', 'm-1')
        self.assertEqual([f['rel_path'] for f in saved['files']], ['ok.txt'])
        self.assertNotIn('TOKEN', json.dumps(saved))
        for path in self.store.root.rglob('*'):
            self.assertNotIn(b'TOKEN', path.read_bytes() if path.is_file() else b'')
        # A tampered manifest cannot reach one either.
        manifest = self.store.root / 't-1/m-1/manifest.json'
        data = json.loads(manifest.read_text())
        data['files'][0]['path'] = str(self.project / '.env')
        manifest.write_text(json.dumps(data))
        self.assertFalse(self.store.revert('t-1', 'm-1', allow_overwrite_external=True)['ok'])
        self.assertEqual((self.project / '.env').read_text(), 'TOKEN-AFTER\n')

    def test_limits(self):
        for n in range(30):
            self.write(f'f{n:02}.txt', f'{n}\n' * 10)
        self.write('large.txt', 'x' * 5000)
        with patch.multiple(checkpoints, MAX_SNAPSHOT_FILES=12, MAX_FILE_BYTES=1000):
            info = self.store.begin('t-1', 'm-1', [self.project])
            self.assertEqual(info['files'], 12)
            self.assertLessEqual(len(list((self.store.root / 't-1/m-1').iterdir())), 12)
            for path in self.project.iterdir():
                path.write_text('changed\n')
            saved = self.store.finish('t-1', 'm-1')
        # Every change is named. Only copied files can be compared and restored.
        self.assertEqual(saved['files_changed'], 31)
        self.assertEqual(sum(f['can_revert'] for f in saved['files']), 12)
        large = next(f for f in saved['files'] if f['rel_path'] == 'large.txt')
        self.assertEqual((large['can_revert'], large['too_large'], large['diff']), (False, True, ''))
        review = self.store.check('t-1', 'm-1')
        self.assertEqual((review['can_revert'], len(review['unrevertable'])), (True, 19))
        self.assertEqual(self.store.revert('t-1', 'm-1')['files_restored'], 12)
        self.assertEqual(large['path'] and (self.project / 'large.txt').read_text(), 'changed\n')
        with patch.object(checkpoints, 'MAX_TOTAL_BYTES', 100):
            self.assertLessEqual(self.store.begin('t-1', 'm-2', [self.project])['bytes'], 100)
        # With an incomplete list, an unknown file may have been there all along. Never offer to delete it.
        with patch.object(checkpoints, 'MAX_TRACKED_FILES', 5):
            saved = self.turn(lambda: self.write('brand-new.txt', 'x\n'), 'm-3')
        self.assertIsNone(saved)

    def test_diffs_and_patch_stay_bounded(self):
        def change():
            for n in range(130):
                self.write(f'gen/{n:03}.txt', f'row {n}\n' * 400)
            self.write('huge.txt', 'y' * 90 + '\n' + 'z\n' * 90_000)
        saved = self.turn(change)
        self.assertEqual((saved['files_changed'], len(saved['files'])), (131, checkpoints.MAX_LISTED_FILES))
        self.assertEqual(saved['added_lines'], 130 * 400 + 90_001)
        self.assertLessEqual(sum(len(f['diff']) for f in saved['files']), checkpoints.MAX_DIFF_TOTAL_BYTES + 1024)
        self.assertLessEqual(len(saved['patch']), checkpoints.MAX_PATCH_BYTES + 16 * 1024)
        self.assertIn('# b/huge.txt: added, too large to include', saved['patch'])
        self.assertEqual(self.store.revert('t-1', 'm-1')['files_restored'], 131)
        self.assertEqual(self.tree(), {})

    def test_generated_folders_are_skipped(self):
        def change():
            for name in ('node_modules/x.js', '__pycache__/a.pyc', '.venv/bin/p', 'target/o', 'dist/b.js', '.cache/c', '.git/HEAD'):
                self.write(name, 'x\n')
            self.write('src/x.js', 'x\n')
        self.assertEqual([f['rel_path'] for f in self.turn(change)['files']], ['src/x.js'])

    def test_later_edits_stop_a_revert_until_allowed(self):
        kept, edited, added = self.write('a.txt', 'a1\n'), self.write('b.txt', 'b1\n'), self.project / 'c.txt'
        gone = self.write('d.txt', 'd1\n')

        def change():
            kept.write_text('a2\n')
            edited.write_text('b2\n')
            added.write_text('c2\n')
            gone.unlink()
        self.turn(change)
        edited.write_text('b3 mine\n')
        added.write_text('c3 mine\n')
        gone.write_text('d3 mine\n')
        review = self.store.check('t-1', 'm-1')
        self.assertEqual(review['external_edits'], ['b.txt', 'c.txt', 'd.txt'])
        self.assertIn('Changed since this turn: b.txt, c.txt and d.txt.', review['summary'])
        refused = self.store.revert('t-1', 'm-1')
        self.assertEqual((refused['ok'], refused['external_edits'], refused['files_restored']),
                         (False, ['b.txt', 'c.txt', 'd.txt'], 0))
        self.assertEqual((kept.read_text(), edited.read_text()), ('a2\n', 'b3 mine\n'))
        self.assertTrue(self.store.revert('t-1', 'm-1', allow_overwrite_external=True)['ok'])
        self.assertEqual((kept.read_text(), edited.read_text(), added.exists(), gone.read_text()),
                         ('a1\n', 'b1\n', False, 'd1\n'))

    def test_a_file_already_put_back_is_not_a_conflict(self):
        path = self.write('a.txt', 'one\n')
        self.turn(lambda: path.write_text('two\n'))
        path.write_text('one\n')
        self.assertEqual(self.store.check('t-1', 'm-1')['external_edits'], [])
        self.assertEqual(self.store.revert('t-1', 'm-1')['files_restored'], 1)

    def test_failed_copy_changes_nothing(self):
        paths = [self.write(f'{n}.txt', 'one\n') for n in range(3)]
        self.turn(lambda: [p.write_text('two\n') for p in paths])
        real, calls = os.fsync, []

        def fsync(fd):
            calls.append(fd)
            if len(calls) == 3:
                raise OSError(28, 'No space left on device')
            real(fd)
        with patch('assistant_checkpoints.os.fsync', fsync):
            result = self.store.revert('t-1', 'm-1')
        self.assertEqual((result['ok'], result['error']), (False, 'Nothing was restored. No space left on device.'))
        self.assertEqual({p.name: p.read_text() for p in self.project.iterdir()}, {f'{n}.txt': 'two\n' for n in range(3)})

    def test_damaged_copy_is_refused(self):
        path = self.write('a.txt', 'one\n')
        self.turn(lambda: path.write_text('two\n'))
        copy = next(p for p in (self.store.root / 't-1/m-1').iterdir() if p.name != 'manifest.json')
        copy.write_text('tampered\n')
        self.assertFalse(self.store.revert('t-1', 'm-1')['ok'])
        self.assertEqual(path.read_text(), 'two\n')

    def test_retention_keeps_the_newest_turns(self):
        path = self.write('a.txt', '0\n')
        with patch.object(checkpoints, 'MAX_TURNS', 3):
            for n in range(1, 6):
                self.turn(lambda: path.write_text(f'{n}\n'), f'm-{n}')
                kept = self.store.prune('t-1')
        self.assertEqual(kept, {'m-3', 'm-4', 'm-5'})
        self.assertEqual({p.name for p in (self.store.root / 't-1').iterdir()}, kept)
        with self.assertRaisesRegex(ValueError, 'no longer available'):
            self.store.check('t-1', 'm-1')
        self.store.retain_threads(['t-1'])
        self.assertTrue((self.store.root / 't-1').is_dir())
        self.store.retain_threads(['t-2'])
        self.assertFalse((self.store.root / 't-1').exists())

    def test_same_name_in_two_folders(self):
        other = self.home / 'Projects/lib'
        other.mkdir()
        (other / 'a.txt').write_text('1\n')
        self.write('a.txt', '1\n')
        self.store.begin('t-1', 'm-1', [self.project, other, self.project / '.'])
        (other / 'a.txt').write_text('2\n')
        self.write('a.txt', '2\n')
        self.assertEqual([f['rel_path'] for f in self.store.finish('t-1', 'm-1')['files']], ['app/a.txt', 'lib/a.txt'])


@unittest.skipUnless(shutil.which('git'), 'needs git')
class GitTests(CheckpointCase):
    def setUp(self):
        super().setUp()
        self.git('init', '-q')
        self.write('.gitignore', '*.log\nbuild/\n')
        self.write('a.txt', 'one\ntwo\nthree\n')
        self.write('b.txt', 'b\n')
        self.git('add', '.')
        self.git('commit', '-qm', 'Start')
        past = time.time() - 60
        for name in ('.gitignore', 'a.txt', 'b.txt'):  # older than the index, as in a real checkout
            os.utime(self.project / name, (past, past))
        self.git('update-index', '--refresh')

    def test_revert_keeps_work_that_was_never_committed(self):
        self.write('a.txt', 'one\ntwo, my edit\nthree\n')
        self.write('scratch.md', 'my untracked note\n')
        self.write('build/out.o', 'old\n')
        before, status = self.tree(), self.git('status', '--porcelain')

        def change():
            self.write('a.txt', 'one\ntwo, my edit\nthree, theirs\n')
            self.write('scratch.md', 'rewritten\n')
            self.write('b.txt', 'B\n')
            self.write('new.txt', 'new\n')
            self.write('build/out.o', 'new\n')
            self.write('debug.log', 'noise\n')
        saved = self.turn(change)
        self.assertTrue(saved['git_detected'])
        self.assertEqual([f['rel_path'] for f in saved['files']], ['a.txt', 'b.txt', 'new.txt', 'scratch.md'])
        self.assertIn(' two, my edit\n-three\n+three, theirs\n', saved['patch'])
        self.assertTrue(self.store.revert('t-1', 'm-1')['ok'])
        self.assertEqual(self.tree(), before | {'build/out.o': b'new\n', 'debug.log': b'noise\n'})
        self.assertEqual(self.git('status', '--porcelain'), status)

    def test_a_commit_during_the_turn(self):
        self.write('a.txt', 'dirty\n')

        def change():
            self.write('a.txt', 'agent\n')
            self.git('commit', '-qam', 'Agent')
        self.assertEqual([f['rel_path'] for f in self.turn(change)['files']], ['a.txt'])
        self.store.revert('t-1', 'm-1')
        self.assertEqual((self.project / 'a.txt').read_text(), 'dirty\n')

    def test_committed_files_past_the_limit_come_from_git(self):
        self.write('b.txt', 'uncommitted\n')
        with patch.object(checkpoints, 'MAX_SNAPSHOT_FILES', 1):
            self.store.begin('t-1', 'm-1', [self.project])
        copies = [p.read_text() for p in (self.store.root / 't-1/m-1').iterdir()]
        self.assertEqual(copies, ['uncommitted\n'])  # unsaved work gets the first copy
        self.write('a.txt', 'agent\n')
        self.write('b.txt', 'agent\n')
        saved = self.store.finish('t-1', 'm-1')
        self.assertEqual([f['can_revert'] for f in saved['files']], [True, True])
        self.store.revert('t-1', 'm-1')
        self.assertEqual(((self.project / 'a.txt').read_text(), (self.project / 'b.txt').read_text()),
                         ('one\ntwo\nthree\n', 'uncommitted\n'))

    def test_converted_files_are_not_guessed(self):
        self.write('.gitattributes', '*.txt text eol=crlf\n')
        self.write('a.txt', 'one\r\ntwo\r\n')
        self.git('add', '.')
        self.git('commit', '-qm', 'CRLF')
        past = time.time() - 60
        os.utime(self.project / 'a.txt', (past, past))
        self.git('update-index', '--refresh')
        with patch.object(checkpoints, 'MAX_SNAPSHOT_FILES', 1):
            os.utime(self.project / 'b.txt')
            self.store.begin('t-1', 'm-1', [self.project])
        self.write('a.txt', 'agent\n')
        self.assertFalse(self.store.finish('t-1', 'm-1')['files'][0]['can_revert'])

    def test_an_ignored_file_is_never_mistaken_for_a_new_one(self):
        self.write('build/keep.dat', 'mine\n')
        self.write('mine.log', 'mine\n')
        saved = self.turn(lambda: self.write('.gitignore', ''))
        self.assertEqual([f['rel_path'] for f in saved['files']], ['.gitignore'])
        self.assertTrue(self.store.revert('t-1', 'm-1')['ok'])
        self.assertEqual((self.project / 'mine.log').read_text(), 'mine\n')
        # The same when the repository itself disappears.
        self.write('a.txt', 'x\n')
        saved = self.turn(lambda: (shutil.rmtree(self.project / '.git'), self.write('a.txt', 'y\n')), 'm-2')
        self.assertEqual([f['rel_path'] for f in saved['files']], ['a.txt'])

    def test_repository_configuration_runs_nothing(self):
        marker = self.home / 'ran'
        hook = self.home / 'hook'
        hook.write_text(f'#!/bin/sh\ntouch {marker}\ncat\n')
        hook.chmod(0o755)
        self.write('.gitattributes', '* filter=evil\n')
        for key in ('core.fsmonitor', 'filter.evil.clean', 'filter.evil.smudge', 'filter.evil.process', 'core.pager'):
            self.git('config', key, str(hook))
        self.assertIsNotNone(self.turn(lambda: self.write('a.txt', 'agent\n')))
        self.assertFalse(marker.exists())

    def test_nested_repository_and_subfolder(self):
        nested = self.project / 'vendor/lib'
        nested.mkdir(parents=True)
        subprocess.run(['git', 'init', '-q', str(nested)], check=True)
        (nested / '.gitignore').write_text('*.o\n')
        (nested / 'x.c').write_text('1\n')

        def change():
            (nested / 'x.c').write_text('2\n')
            (nested / 'x.o').write_text('2\n')
        self.assertEqual([f['rel_path'] for f in self.turn(change)['files']], ['vendor/lib/x.c'])
        self.write('sub/in.txt', '1\n')
        self.store.begin('t-1', 'm-2', [self.project / 'sub'])
        self.write('sub/in.txt', '2\n')
        self.write('a.txt', 'outside the attached folder\n')
        self.assertEqual([f['rel_path'] for f in self.store.finish('t-1', 'm-2')['files']], ['in.txt'])


class BrokerTests(CheckpointCase):
    def broker(self, change=lambda: None, *, desktop=None, personal: bool = True) -> AssistantBroker:
        self.change = change

        def provider(_spec, _request, callbacks, handle, _runtime):
            self.change()
            callbacks.on_text_delta('Done.')
            return 'Done.'
        self.enterContext(patch.object(assistant_broker, 'execute_provider_turn', provider))
        broker = AssistantBroker(
            desktop, runtime_dir=self.runtime, out_dir=self.runtime, home_dir=self.home, personal=personal,
            pref_path=self.home / 'prefs.json', threads_path=self.home / 'threads.json')
        self.addCleanup(broker.shutdown)
        broker._dispatch_ui_op({'op': 'attach_folder', 'path': str(self.project)})
        return broker

    def send(self, broker, text: str = 'Go') -> tuple[str, dict]:
        tid = broker.active_thread_id
        broker.send_prompt(tid, text)
        deadline = time.monotonic() + 10
        while broker.active_turn_count() and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertEqual(broker.active_turn_count(), 0)
        return tid, broker._find_thread_locked(tid)['messages'][-1]

    def test_turn_card_state_and_revert(self):
        path = self.write('a.txt', 'one\n')
        broker = self.broker(lambda: path.write_text('two\n'))
        tid, message = self.send(broker)
        saved = message['checkpoint']
        self.assertEqual((saved['checkpoint_id'], saved['files_changed']), (message['id'], 1))
        # Diffs stay out of the state sent on every token.
        public = broker.ui_state_payload()['threads'][0]['messages'][-1]['checkpoint']
        self.assertNotIn('patch', public)
        self.assertNotIn('diff', public['files'][0])
        self.assertEqual(public['files'][0]['rel_path'], 'a.txt')
        self.assertIn('+two', broker.get_checkpoint(tid, message['id'])['patch'])
        self.assertIn('+two', saved['files'][0]['diff'])

        self.assertTrue(broker.check_revert_turn(tid, message['id'])['can_revert'])
        broker._find_thread_locked(tid)['running'] = True
        with self.assertRaisesRegex(ValueError, 'Wait for the current reply'):
            broker.revert_turn_changes(tid, message['id'])
        broker._find_thread_locked(tid)['running'] = False
        path.write_text('mine\n')
        self.assertEqual(broker.revert_turn_changes(tid, message['id'])['external_edits'], ['a.txt'])
        self.assertFalse(saved['reverted'])
        revert = {'op': 'revert_turn_changes', 'thread_id': tid, 'message_id': message['id']}
        status = lambda: broker._find_thread_locked(tid)['status']
        broker._dispatch_ui_op(revert)
        self.assertIn('a.txt. Nothing was restored', status())
        broker._dispatch_ui_op(revert | {'op': 'get_checkpoint'})
        self.assertIn('Nothing was restored', status())
        broker._dispatch_ui_op(revert | {'allow_overwrite_external': True})
        self.assertEqual(status(), '')   # the refusal does not outlive the revert
        self.assertEqual(path.read_text(), 'one\n')
        stored = json.loads((self.home / 'threads.json').read_text())['threads'][0]['messages'][-1]['checkpoint']
        self.assertEqual((stored['reverted'], stored['files_restored'], stored['can_revert']), (True, 1, False))
        self.assertGreater(stored['reverted_at'], 0)
        with self.assertRaisesRegex(ValueError, 'already reverted'):
            broker.revert_turn_changes(tid, message['id'])

    def test_since_start_review_fetches_each_turn_diff_on_demand(self):
        first = self.write('first.txt', 'before one\n')
        second = self.write('second.txt', 'before two\n')
        changes = iter((lambda: first.write_text('after one\n'), lambda: second.write_text('after two\n')))
        broker = self.broker(lambda: next(changes)())
        tid, first_message = self.send(broker, 'Change the first file')
        _, second_message = self.send(broker, 'Change the second file')

        public = broker.ui_state_payload()['threads'][0]['messages']
        checkpoints = [message for message in public if message.get('checkpoint')]
        self.assertEqual([message['id'] for message in checkpoints], [first_message['id'], second_message['id']])
        self.assertTrue(all('diff' not in file for message in checkpoints
                            for file in message['checkpoint']['files']))

        for message, expected in ((first_message, 'first.txt'), (second_message, 'second.txt')):
            loaded = broker.get_checkpoint(tid, message['id'])
            self.assertEqual(len(loaded['diffs']), message['checkpoint']['files_changed'])
            self.assertIn(expected, loaded['diffs'][0])

    def test_image_comparison_uses_saved_pixels_and_stays_out_of_state(self):
        import base64
        import io
        from PIL import Image
        path = self.project / 'preview.png'
        Image.new('RGB', (800, 450), 'red').save(path)
        opened = []
        desktop = SimpleNamespace(open=lambda name, args=None: opened.append((name, args)))
        broker = self.broker(lambda: Image.new('RGB', (800, 450), 'blue').save(path), desktop=desktop)
        tid, message = self.send(broker)
        broker.open_checkpoint_file(tid, message['id'], str(path))
        self.assertEqual(opened, [('Preview', [str(path)])])
        path.write_bytes(b'later edit')
        public = broker.ui_state_payload()['threads'][0]['messages'][-1]['checkpoint']
        self.assertNotIn('preview_blob', public)
        self.assertNotIn('previews', public)
        pair = broker.get_checkpoint(tid, message['id'])['previews']['0']
        pixels = [Image.open(io.BytesIO(base64.b64decode(data))) for data in pair]
        self.assertEqual([p.size for p in pixels], [(320, 180)] * 2)
        self.assertEqual([p.getpixel((1, 1))[:3] for p in pixels], [(255, 0, 0), (0, 0, 255)])
        broker.set_presentation_hidden(True)
        self.assertNotIn('previews', broker.get_checkpoint(tid, message['id']))

    def test_only_changed_turns_get_a_checkpoint(self):
        broker = self.broker()
        self.assertNotIn('checkpoint', self.send(broker)[1])
        # A chip staged for the next message is the user's, not the turn's.
        note = self.home / 'n.txt'
        note.write_text('x')
        self.change = lambda: broker.stage_file_attachment(note, thread_id=broker.active_thread_id)
        self.assertNotIn('checkpoint', self.send(broker)[1])
        scratch = self.home / 'LumenStep/Assistant' / broker.active_thread_id
        self.change = lambda: (scratch / 'made.md').write_text('hi\n')
        self.assertEqual(self.send(broker)[1]['checkpoint']['files'][0]['rel_path'], 'made.md')

    def test_failed_and_stopped_turns_keep_their_changes(self):
        def fail():
            self.write('half.txt', 'half\n')
            raise RuntimeError('Lost connection.')
        broker = self.broker(fail)
        _tid, message = self.send(broker)
        self.assertEqual((message['error'], message['checkpoint']['files'][0]['status']), ('Lost connection.', 'added'))

        def stop():
            self.write('half.txt', 'more\n')
            broker.stop_turn(broker.active_thread_id)
        self.change = stop
        _tid, message = self.send(broker)
        self.assertTrue(message['stopped'])
        self.assertEqual(message['checkpoint']['files'][0]['status'], 'modified')

    def test_a_checkpoint_problem_never_breaks_a_turn(self):
        broker = self.broker(lambda: self.write('a.txt', 'x\n'))
        with patch.object(broker.checkpoints, 'begin', side_effect=OSError('disk')), \
                patch.object(broker.checkpoints, 'finish', side_effect=ValueError('bad')), patch('builtins.print'):
            _tid, message = self.send(broker)
        self.assertEqual((message['text'], message['error']), ('Done.', ''))
        self.assertNotIn('checkpoint', message)

    def test_locked_session_refuses_every_command(self):
        path = self.write('a.txt', 'one\n')
        broker = self.broker(lambda: path.write_text('two\n'))
        tid, message = self.send(broker)
        (self.runtime / 'locked').touch()
        for call in (broker.check_revert_turn, broker.revert_turn_changes, broker.open_checkpoint_file, broker.get_checkpoint):
            with self.assertRaisesRegex(RuntimeError, 'locked'):
                call(tid, message['id'])
        broker._dispatch_ui_op({'op': 'revert_turn_changes', 'thread_id': tid, 'message_id': message['id']})
        self.assertEqual(broker._find_thread_locked(tid)['status'], 'Session is locked.')
        self.assertEqual(path.read_text(), 'two\n')

    def test_open_in_editor(self):
        path = self.write('a.txt', 'one\ntwo\nthree\n')
        gone = self.write('0-gone.txt', 'x\n')
        opened = []
        desktop = SimpleNamespace(open=lambda name, args=None: opened.append((name, args)))
        broker = self.broker(lambda: (path.write_text('one\ntwo\nTHREE\n'), gone.unlink()), desktop=desktop)
        tid, message = self.send(broker)
        # The first file is deleted, so the turn opens the next one.
        broker.open_checkpoint_file(tid, message['id'])
        self.assertEqual(opened, [('Editor', ['-LumenGuarded', 'YES', '-LumenLine', '3', str(path)])])
        with self.assertRaises(ValueError):
            broker.open_checkpoint_file(tid, message['id'], '/etc/hostname')
        calls = []
        desktop.mcp = SimpleNamespace(
            _dbus_app_mcp_perform=lambda *args: calls.append(args) or {'ok': True},
            snapshot=lambda: {'enabled': True})
        broker.open_checkpoint_file(tid, message['id'], str(path))
        self.assertEqual(calls, [('org.lumenstep.editor', 'open_file', {'path': str(path), 'line': 3})])
        for change in (path.unlink, lambda: path.symlink_to('/etc/hostname')):
            change()
            broker._show_status(tid, '')
            broker._dispatch_ui_op({'op': 'open_checkpoint_file', 'thread_id': tid, 'message_id': message['id'], 'path': str(path)})
            deadline = time.monotonic() + 5     # Editor is asked on a thread
            while not broker._find_thread_locked(tid)['status'] and time.monotonic() < deadline:
                time.sleep(0.005)
            self.assertEqual(broker._find_thread_locked(tid)['status'], 'a.txt is no longer in app.')
        self.assertEqual((len(opened), len(calls)), (1, 1))

    def test_closing_a_thread_deletes_its_copies(self):
        path = self.write('a.txt', 'one\n')
        broker = self.broker(lambda: path.write_text('two\n'))
        tid, _message = self.send(broker)
        folder = broker.checkpoints.root / tid
        self.assertTrue(folder.is_dir())
        broker._dispatch_ui_op({'op': 'close_thread', 'thread_id': tid})
        self.assertFalse(folder.exists())

        # So does closing it while the turn still runs.
        path.write_text('one\n')
        broker._dispatch_ui_op({'op': 'attach_folder', 'path': str(self.project)})
        tid = broker.active_thread_id
        self.change = lambda: (path.write_text('two\n'), broker._dispatch_ui_op({'op': 'close_thread', 'thread_id': tid}))
        broker.send_prompt(tid, 'Go')
        deadline = time.monotonic() + 10
        while tid in broker._turn_handles and time.monotonic() < deadline:
            time.sleep(0.01)
        self.assertFalse((broker.checkpoints.root / tid).exists())
        # And a restart removes copies whose thread is gone.
        (broker.checkpoints.root / 't-lost/m-1').mkdir(parents=True)
        self.broker()
        self.assertFalse((broker.checkpoints.root / 't-lost').exists())

    def test_old_turns_keep_their_counts_only(self):
        path = self.write('a.txt', '0\n')
        broker = self.broker(lambda: path.write_text(path.read_text() + 'more\n'))
        with patch.object(checkpoints, 'MAX_TURNS', 1):
            tid, first = self.send(broker)
            _tid, second = self.send(broker)
        self.assertEqual((first['checkpoint']['expired'], first['checkpoint']['can_revert'], first['checkpoint']['patch'],
                          first['checkpoint']['added_lines']), (True, False, '', 1))
        self.assertTrue(second['checkpoint']['can_revert'])
        with self.assertRaisesRegex(ValueError, 'no longer available'):
            broker.check_revert_turn(tid, first['id'])


if __name__ == '__main__':
    unittest.main()
