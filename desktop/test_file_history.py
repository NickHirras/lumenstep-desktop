# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for File History helper, desktop/file_history.py, and FICLONE checkpoints."""
from __future__ import annotations

import datetime
import errno
import io
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import assistant_checkpoints as checkpoints
from assistant_checkpoints import FICLONE, TurnCheckpoints
import file_history

ROOT = Path(__file__).resolve().parent.parent
HISTORY_BIN = ROOT / 'restore' / 'history'
BANNED_TERMS = re.compile(
    r'\b(?:Btrfs|btrfs-progs|snapper|subvolume|@home|@snapshots|@rootfs|UDisks|polkit|systemd|D-Bus|rclone|LUKS|LUKS2|cryptsetup|APT|FICLONE|reflink|qgroup|csum)\b'
)


def _mode(path: Path) -> int:
    return stat.S_IMODE(path.stat().st_mode)


class FileHistoryHelperTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        base = Path(self.tmp.name)
        self.home = base / 'home'
        self.history = self.home / '.history'
        self.config = base / 'config' / 'history.json'
        self.backup = base / 'backup'
        self.home.mkdir(parents=True)
        (self.home / 'Documents').mkdir()
        (self.home / 'Documents' / 'budget.txt').write_text('v1\n', encoding='utf-8')
        # Automatically excluded folders.
        for rel in ('.cache', '.local/share/Trash', '.local/share/containers',
                    '.local/share/lumenstep', '.local/share/lumenstep-vms'):
            folder = self.home / rel
            folder.mkdir(parents=True)
            (folder / 'skip.bin').write_text('ignored\n', encoding='utf-8')
        # Symlink that must never be followed.
        outside = base / 'outside.txt'
        outside.write_text('secret\n', encoding='utf-8')
        os.symlink(outside, self.home / 'Documents' / 'link.txt')

        self.env_patch = mock.patch.dict(os.environ, {
            'HOME': str(self.home),
            'USER': 'maya',
            'LUMEN_HISTORY_HELPER': str(HISTORY_BIN),
            'LUMEN_HISTORY_SOURCE': str(self.home),
            'LUMEN_HISTORY_DIR': str(self.history),
            'LUMEN_HISTORY_CONFIG': str(self.config),
            'LUMEN_BACKUP_HISTORY_DIR': str(self.backup),
            'LUMEN_HISTORY_SCRUB_STATE': json.dumps({
                'state': 'healthy', 'checked': '2026-12-28T09:00:00-06:00', 'errors': 0,
            }),
            'LUMEN_HISTORY_REMOVABLE_JSON': json.dumps([
                {'device': '/dev/sdb', 'name': 'USB Backup Disk', 'size_bytes': 128000000000, 'volumes': ['Data']},
            ]),
        })
        self.env_patch.start()
        self.addCleanup(self.env_patch.stop)

    def test_status_schema_create_exclusions_and_read_only_snapshots(self):
        info = file_history.status()
        self.assertEqual(info['event'], 'status')
        for key in ('available', 'filesystem', 'local_enabled', 'snapshot_count', 'oldest', 'latest',
                    'history_bytes', 'free_bytes', 'total_bytes', 'excluded', 'auto_excluded',
                    'scrub', 'backup_drive', 'removable_drives'):
            self.assertIn(key, info)
        self.assertEqual(info['auto_excluded'],
                         ['Caches', 'Trash', 'Containers', 'Downloaded AI models', 'Virtual machines'])
        self.assertEqual(info['scrub']['state'], 'healthy')
        self.assertEqual(info['removable_drives'][0]['device'], '/dev/sdb')

        created = file_history.create_snapshot('hourly', 'Saved automatically')
        snap = created['snapshot']
        self.assertEqual((snap['kind'], snap['label'], snap['source']), ('hourly', 'Saved automatically', 'local'))
        self.assertEqual(_mode(self.history), 0o700)
        snap_dir = self.history / snap['id']
        self.assertEqual(_mode(snap_dir), 0o700)
        self.assertEqual(_mode(snap_dir / 'meta.json'), 0o600)
        # Snapshot files are read-only and never hardlinked to live mutable files.
        budget_copy = snap_dir / 'files' / 'Documents' / 'budget.txt'
        live_budget = self.home / 'Documents' / 'budget.txt'
        self.assertEqual(budget_copy.read_text(), 'v1\n')
        self.assertEqual(_mode(budget_copy) & 0o200, 0)
        self.assertNotEqual(budget_copy.stat().st_ino, live_budget.stat().st_ino)
        live_budget.write_text('v2\n', encoding='utf-8')
        self.assertEqual(budget_copy.read_text(), 'v1\n')
        # Excluded directories and symlinks are omitted.
        self.assertFalse((snap_dir / 'files' / '.history').exists())
        self.assertFalse((snap_dir / 'files' / '.cache').exists())
        self.assertFalse((snap_dir / 'files' / '.local' / 'share' / 'Trash').exists())
        self.assertFalse((snap_dir / 'files' / '.local' / 'share' / 'containers').exists())
        self.assertFalse((snap_dir / 'files' / '.local' / 'share' / 'lumenstep').exists())
        self.assertFalse((snap_dir / 'files' / '.local' / 'share' / 'lumenstep-vms').exists())
        self.assertFalse((snap_dir / 'files' / 'Documents' / 'link.txt').exists())

        local = file_history.read_local_snapshots(self.home)
        self.assertEqual([item['id'] for item in local], [snap['id']])

    def test_list_path_changed_flags_and_drive_merge(self):
        first = file_history.create_snapshot('hourly')['snapshot']
        # Untouched second snapshot.
        second = file_history.create_snapshot('hourly')['snapshot']
        (self.home / 'Documents' / 'budget.txt').write_text('v2\n', encoding='utf-8')
        third = file_history.create_snapshot('assistant')['snapshot']
        self.assertEqual(third['label'], 'Before Assistant edit')
        # Add a connected backup drive snapshot with a distinct id.
        drive_snap = self.backup / 'maya' / '20261229-010000-backup'
        (drive_snap / 'files' / 'Documents').mkdir(parents=True)
        (drive_snap / 'files' / 'Documents' / 'budget.txt').write_text('v0\n', encoding='utf-8')
        (drive_snap / 'meta.json').write_text(json.dumps({
            'id': '20261229-010000-backup',
            'date': '2026-12-29T01:00:00-06:00',
            'timestamp': 1,
            'kind': 'backup',
            'label': 'Saved to backup drive',
            'source': 'drive',
            'drive_name': 'Desk Backup',
            'generation': 1,
        }))
        (self.backup / 'drive.json').write_text(json.dumps({
            'uuid': 'drv-1', 'name': 'Desk Backup', 'encrypted': True, 'last_backup': '2026-12-29T01:00:00-06:00',
        }))

        listed = file_history.list_snapshots('Documents/budget.txt')
        by_id = {item['id']: item for item in listed}
        self.assertEqual(by_id['20261229-010000-backup']['source'], 'drive')
        self.assertEqual(by_id['20261229-010000-backup']['drive_name'], 'Desk Backup')
        self.assertTrue(by_id['20261229-010000-backup']['changed'])
        self.assertTrue(by_id[first['id']]['changed'])
        self.assertFalse(by_id[second['id']]['changed'])
        self.assertTrue(by_id[third['id']]['changed'])
        self.assertEqual(listed[0]['id'], third['id'])

    def test_set_enabled_and_excluded_validation(self):
        st = file_history.set_enabled(False)
        self.assertFalse(st['local_enabled'])
        skipped = file_history.create_snapshot('hourly')
        self.assertEqual(skipped, {'event': 'skipped', 'reason': 'disabled'})
        manual = file_history.create_snapshot('manual', 'Before upgrade')
        self.assertEqual(manual['event'], 'created')
        self.assertTrue(file_history.set_enabled(True)['local_enabled'])

        (self.home / 'BigScratch').mkdir()
        st = file_history.add_excluded('~/BigScratch')
        self.assertEqual(st['excluded'], ['BigScratch'])
        st = file_history.remove_excluded('BigScratch')
        self.assertEqual(st['excluded'], [])

        outside_dir = Path(self.tmp.name) / 'etc-fake'
        outside_dir.mkdir()
        os.symlink(outside_dir, self.home / 'escape-link')
        for bad in ('/etc', '../outside', str(self.home), '.history', 'escape-link'):
            with self.assertRaises(file_history.FileHistoryError):
                file_history.add_excluded(bad)

    def test_thin_protects_manual_milestones(self):
        now_ts = int(time.time())
        old_ts = now_ts - 48 * 3600
        ancient_ts = now_ts - 40 * 86400
        for snap_id, ts, kind in (
            ('20261227-100000-hourly', old_ts, 'hourly'),
            ('20261119-100000-hourly', ancient_ts, 'hourly'),
            ('20261119-110000-manual', ancient_ts, 'manual'),
            ('20261229-120000-hourly', now_ts - 60, 'hourly'),
        ):
            folder = self.history / snap_id
            (folder / 'files').mkdir(parents=True)
            (folder / 'files' / f'{snap_id}.txt').write_text('data\n' * 100)
            (folder / 'meta.json').write_text(json.dumps({
                'id': snap_id,
                'date': datetime.datetime.fromtimestamp(ts).astimezone().isoformat(timespec='seconds'),
                'timestamp': ts,
                'kind': kind,
                'label': 'Saved milestone' if kind == 'manual' else 'Saved automatically',
                'source': 'local',
                'generation': 1,
            }))

        res = file_history.thin_snapshots(keep_hours=24)
        self.assertEqual(res['event'], 'thinned')
        self.assertEqual(res['removed'], 2)
        self.assertGreater(res['freed_bytes'], 0)
        remaining = {item['id'] for item in file_history.read_local_snapshots(self.home)}
        self.assertEqual(remaining, {'20261119-110000-manual', '20261229-120000-hourly'})

    def test_backup_setup_run_forget_and_secret_hygiene(self):
        secret = 'correct-horse-backup-phrase-99'
        # Internal drive must be rejected.
        with self.assertRaises(file_history.FileHistoryError) as ctx:
            file_history.backup_setup(device='/dev/nvme0n1', name='Wrong', encrypt=True, password=secret)
        self.assertEqual(ctx.exception.code, 'internal-drive')

        progress = []
        done = file_history.backup_setup(
            device='/dev/sdb', name='Studio Backup', encrypt=True, password=secret,
            on_progress=progress.append,
        )
        self.assertEqual(done['event'], 'done')
        self.assertTrue(progress)
        self.assertNotIn(secret, json.dumps(done))
        self.assertNotIn(secret, self.config.read_text())
        drive_meta = json.loads((self.backup / 'drive.json').read_text())
        self.assertEqual(drive_meta['name'], 'Studio Backup')
        self.assertTrue(drive_meta['encrypted'])
        self.assertNotIn(secret, json.dumps(drive_meta))

        st = file_history.status()
        self.assertTrue(st['backup_drive']['configured'])
        self.assertTrue(st['backup_drive']['connected'])

        ran = file_history.backup_run(password=secret)
        self.assertEqual(ran['event'], 'done')
        self.assertTrue(ran['last_backup'])

        forgot = file_history.backup_forget()
        self.assertFalse(forgot['backup_drive']['configured'])
        # Forgetting never erases the backup drive contents.
        self.assertTrue((self.backup / 'drive.json').is_file())

    def test_btrfs_command_path_with_stand_in_tools(self):
        bin_dir = Path(self.tmp.name) / 'fake-bin'
        bin_dir.mkdir()
        log_file = Path(self.tmp.name) / 'cmds.log'

        def make_tool(name, body):
            path = bin_dir / name
            path.write_text('#!/usr/bin/python3\n' + body)
            path.chmod(0o755)

        make_tool('findmnt', 'import sys; print("btrfs /@home uuid-home")\n')
        make_tool(
            'btrfs',
            f'''import os, sys
from pathlib import Path
with open({str(log_file)!r}, "a") as log:
    log.write("btrfs " + " ".join(sys.argv[1:]) + "\\n")
if sys.argv[1:3] == ["subvolume", "show"]:
    print("Generation: 42")
elif sys.argv[1:3] == ["subvolume", "snapshot"]:
    Path(sys.argv[-1]).mkdir(parents=True, exist_ok=True)
elif sys.argv[1:3] == ["subvolume", "create"]:
    Path(sys.argv[-1]).mkdir(parents=True, exist_ok=True)
elif sys.argv[1] == "send":
    sys.stdout.write("STREAM")
elif sys.argv[1] == "receive":
    _ = sys.stdin.read()
    Path(sys.argv[-1], "files").mkdir(parents=True, exist_ok=True)
''',
        )
        make_tool(
            'cryptsetup',
            f'''import sys
data = sys.stdin.read()
with open({str(log_file)!r}, "a") as log:
    log.write("cryptsetup " + " ".join(sys.argv[1:]) + f" STDIN_LEN={{len(data)}}\\n")
''',
        )
        make_tool(
            'mkfs.btrfs',
            f'''import sys
with open({str(log_file)!r}, "a") as log:
    log.write("mkfs.btrfs " + " ".join(sys.argv[1:]) + "\\n")
''',
        )
        env = dict(
            os.environ,
            PATH=f'{bin_dir}:{os.environ["PATH"]}',
            LUMEN_HISTORY_FORCE_BTRFS='1',
        )
        env.pop('LUMEN_BACKUP_HISTORY_DIR', None)
        with mock.patch.dict(os.environ, env, clear=True):
            res = file_history.create_snapshot('hourly')
            self.assertEqual(res['snapshot']['generation'], 42)
        logged = log_file.read_text()
        self.assertIn('btrfs subvolume snapshot -r', logged)

    def test_plain_language_has_zero_banned_terms(self):
        source = (ROOT / 'desktop' / 'file_history.py').read_text(encoding='utf-8')
        self.assertEqual(BANNED_TERMS.findall(source), [])
        now = datetime.datetime(2026, 12, 29, 13, 0, tzinfo=datetime.timezone(datetime.timedelta(hours=-6)))
        samples = [
            file_history.format_history_summary({'available': False}),
            file_history.format_history_summary({'available': True, 'local_enabled': False}),
            file_history.format_history_summary({'available': True, 'local_enabled': True, 'snapshot_count': 4, 'history_bytes': 2_800_000_000}),
            file_history.format_backup_summary({'configured': False}),
            file_history.format_backup_summary({'configured': True, 'connected': True, 'name': 'Desk', 'last_backup': now.isoformat(), 'used_bytes': 1000, 'total_bytes': 5000}),
            file_history.format_health_summary({'state': 'healthy', 'checked': '2026-12-28T10:00:00-06:00', 'errors': 0}),
            file_history.format_health_summary({'state': 'warning', 'checked': '', 'errors': 2}),
            file_history.format_source_footer({'date': now.isoformat(), 'source': 'drive', 'drive_name': 'Desk'}),
        ]
        for text in samples:
            self.assertEqual(BANNED_TERMS.findall(text), [], text)
        # Also verify user-facing messages emitted by restore/history carry zero banned terms.
        history_src = HISTORY_BIN.read_text(encoding='utf-8')
        emitted_msgs = re.findall(r"(?:fail|message=)\s*\(?\s*'[^']*'|\bmessage='([^']*)'", history_src)
        for msg in emitted_msgs:
            self.assertEqual(BANNED_TERMS.findall(msg), [], msg)


class CheckpointFicloneTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name).resolve() / 'home'
        self.runtime = self.home.parent / 'run'
        self.project = self.home / 'Projects/app'
        for folder in (self.project, self.runtime):
            folder.mkdir(parents=True)
        self.store = TurnCheckpoints(home_dir=self.home, runtime_dir=self.runtime, personal=True)

    def test_ficlone_attempted_in_keep_and_revert_and_preserves_security(self):
        target = self.project / 'notes.txt'
        target.write_text('alpha\nbeta\n', encoding='utf-8')
        target.chmod(0o666)
        secret = self.project / '.env'
        secret.write_text('API_KEY=secret\n', encoding='utf-8')
        old_umask = os.umask(0)
        self.addCleanup(os.umask, old_umask)

        calls = []

        def fake_ioctl(dst_fd, req, src_fd):
            calls.append(req)
            os.lseek(src_fd, 0, os.SEEK_SET)
            os.ftruncate(dst_fd, 0)
            os.lseek(dst_fd, 0, os.SEEK_SET)
            os.write(dst_fd, os.read(src_fd, 1 << 20))
            return 0

        with mock.patch.object(checkpoints.fcntl, 'ioctl', side_effect=fake_ioctl):
            self.store.begin('t-1', 'm-1', [self.project])
            target.write_text('alpha\ngamma\n', encoding='utf-8')
            secret.write_text('API_KEY=changed\n', encoding='utf-8')
            saved = self.store.finish('t-1', 'm-1')
            self.assertEqual([item['rel_path'] for item in saved['files']], ['notes.txt'])
            blob_dir = self.store.root / 't-1' / 'm-1'
            self.assertEqual({_mode(p) for p in blob_dir.iterdir()}, {0o600})
            keep_calls = len(calls)
            self.assertGreaterEqual(keep_calls, 1)
            self.assertTrue(all(req == FICLONE for req in calls))

            result = self.store.revert('t-1', 'm-1')
            self.assertTrue(result['ok'])
            self.assertGreater(len(calls), keep_calls)
            self.assertEqual(target.read_text(encoding='utf-8'), 'alpha\nbeta\n')
            self.assertEqual(secret.read_text(encoding='utf-8'), 'API_KEY=changed\n')

    def test_ficlone_eopnotsupp_and_bad_clone_fall_back_safely(self):
        target = self.project / 'doc.txt'
        target.write_text('original\n', encoding='utf-8')
        # Case 1: filesystem rejects FICLONE.
        with mock.patch.object(checkpoints.fcntl, 'ioctl', side_effect=OSError(errno.EOPNOTSUPP, 'unsupported')):
            self.store.begin('t-1', 'm-1', [self.project])
            target.write_text('edited\n', encoding='utf-8')
            self.assertIsNotNone(self.store.finish('t-1', 'm-1'))
            self.assertTrue(self.store.revert('t-1', 'm-1')['ok'])
            self.assertEqual(target.read_text(encoding='utf-8'), 'original\n')

        # Case 2: buggy ioctl returns 0 without copying data; digest check forces byte fallback.
        with mock.patch.object(checkpoints.fcntl, 'ioctl', return_value=0):
            self.store.begin('t-1', 'm-2', [self.project])
            target.write_text('edited-2\n', encoding='utf-8')
            self.assertIsNotNone(self.store.finish('t-1', 'm-2'))
            self.assertTrue(self.store.revert('t-1', 'm-2')['ok'])
            self.assertEqual(target.read_text(encoding='utf-8'), 'original\n')

    def test_tampered_blob_and_external_edit_refused(self):
        target = self.project / 'a.txt'
        target.write_text('one\n', encoding='utf-8')
        self.store.begin('t-1', 'm-1', [self.project])
        target.write_text('two\n', encoding='utf-8')
        self.store.finish('t-1', 'm-1')
        # External edit conflict.
        target.write_text('three\n', encoding='utf-8')
        self.assertEqual(self.store.revert('t-1', 'm-1')['external_edits'], ['a.txt'])
        # Tampered blob is refused even when overwriting external edits.
        blob = next(p for p in (self.store.root / 't-1' / 'm-1').iterdir() if p.name != 'manifest.json')
        blob.write_text('corrupt\n', encoding='utf-8')
        self.assertFalse(self.store.revert('t-1', 'm-1', allow_overwrite_external=True)['ok'])
        self.assertEqual(target.read_text(encoding='utf-8'), 'three\n')


class ConsoleBackupsCommandTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        base = Path(self.tmp.name)
        home = base / 'home'
        (home / 'Documents').mkdir(parents=True)
        (home / 'Documents' / 'note.txt').write_text('hello\n', encoding='utf-8')
        self.env_patch = mock.patch.dict(os.environ, {
            'HOME': str(home),
            'USER': 'maya',
            'LUMEN_HISTORY_HELPER': str(HISTORY_BIN),
            'LUMEN_HISTORY_SOURCE': str(home),
            'LUMEN_HISTORY_DIR': str(home / '.history'),
            'LUMEN_HISTORY_CONFIG': str(base / 'config' / 'history.json'),
            'LUMEN_BACKUP_HISTORY_DIR': str(base / 'backup'),
        })
        self.env_patch.start()
        self.addCleanup(self.env_patch.stop)

    def test_console_backups_status_save_list_and_open(self):
        import console_cli
        saved = console_cli.execute(['backups', 'save', 'Before', 'migration'])
        self.assertEqual(saved['snapshot']['kind'], 'manual')
        self.assertIn('Before migration', saved['lines'][0])

        status = console_cli.execute(['backups', 'status'])
        self.assertEqual(status['status']['snapshot_count'], 1)
        self.assertTrue(any('1 snapshot' in line for line in status['lines']))

        listed = console_cli.execute(['backups', 'list', 'Documents'])
        self.assertEqual(len(listed['snapshots']), 1)
        self.assertTrue(any('Before migration' in line for line in listed['lines']))

        with mock.patch.object(console_cli, 'rpc', return_value={'lines': ['Opened']}) as fake_rpc:
            console_cli.execute(['backups', 'open'])
            fake_rpc.assert_called_once_with(['settings', 'open', 'backups'])


class PlugAndForgetHelperTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.home = self.root / 'home'
        (self.home / 'Documents').mkdir(parents=True)
        (self.home / 'Documents' / 'plan.txt').write_text('v1\n', encoding='utf-8')
        self.config = self.root / 'config' / 'history.json'
        self.history = self.home / '.history'
        self.backup = self.root / 'backup'
        self.env_patch = mock.patch.dict(os.environ, {
            'HOME': str(self.home),
            'USER': 'maya',
            'LUMEN_HISTORY_SOURCE': str(self.home),
            'LUMEN_HISTORY_DIR': str(self.history),
            'LUMEN_HISTORY_CONFIG': str(self.config),
            'LUMEN_BACKUP_HISTORY_DIR': str(self.backup),
            'LUMEN_HISTORY_REMOVABLE_JSON': json.dumps([
                {'device': '/dev/sdb', 'name': 'Samsung T7', 'size_bytes': 1_000_000_000, 'volumes': []},
            ]),
        })
        self.env_patch.start()
        self.addCleanup(self.env_patch.stop)

    def _run_history(self, *args, stdin_payload=None, env_extra=None):
        env = dict(os.environ)
        if env_extra:
            env.update(env_extra)
        proc = subprocess.run(
            [sys.executable, '-IB', str(HISTORY_BIN), *args],
            input=(json.dumps(stdin_payload) + '\n') if stdin_payload is not None else '',
            capture_output=True,
            text=True,
            env=env,
            timeout=20,
        )
        events = [json.loads(line) for line in proc.stdout.splitlines() if line.strip()]
        return proc.returncode, events

    def test_backup_setup_stores_luks_and_fs_uuids_and_if_connected_dedupes(self):
        rc, setup_evs = self._run_history(
            'backup-setup',
            stdin_payload={'device': '/dev/sdb', 'name': 'Pocket SSD', 'encrypt': True, 'password': 'pw'},
        )
        self.assertEqual(rc, 0, setup_evs)
        done = next(ev for ev in setup_evs if ev.get('event') == 'done')
        self.assertTrue(done.get('luks_uuid'))
        self.assertTrue(done.get('fs_uuid'))
        self.assertEqual(done['uuid'], done['luks_uuid'])
        cfg = json.loads(self.config.read_text(encoding='utf-8'))
        self.assertEqual(cfg['backup_drive']['luks_uuid'], done['luks_uuid'])
        self.assertEqual(cfg['backup_drive']['fs_uuid'], done['fs_uuid'])

        # Up-to-date backup-run --if-connected skips without creating a duplicate snapshot.
        before_count = len([p for p in self.history.iterdir() if p.is_dir()])
        rc, skip_evs = self._run_history('backup-run', '--if-connected')
        self.assertEqual(rc, 0, skip_evs)
        self.assertEqual(skip_evs[-1], {'event': 'skipped', 'reason': 'up-to-date'})
        self.assertEqual(len([p for p in self.history.iterdir() if p.is_dir()]), before_count)

        # Locked drive without password skips cleanly under --if-connected.
        rc, locked_evs = self._run_history(
            'backup-run', '--if-connected',
            env_extra={'LUMEN_BACKUP_LOCKED': '1'},
        )
        self.assertEqual(rc, 0, locked_evs)
        self.assertEqual(locked_evs[-1], {'event': 'skipped', 'reason': 'locked'})

        # New local snapshot gets synced incrementally on --if-connected.
        rc, _ = self._run_history('create', '--kind', 'hourly', '--label', 'Saved automatically')
        self.assertEqual(rc, 0)
        rc, run_evs = self._run_history('backup-run', '--if-connected', stdin_payload={'password': 'pw'})
        self.assertEqual(rc, 0, run_evs)
        self.assertEqual(run_evs[-1]['event'], 'done')

    def test_polkit_policy_and_systemd_unit(self):
        import xml.etree.ElementTree as ET
        policy = ET.parse(ROOT / 'restore' / 'org.lumenstep.restore.policy').getroot()
        actions = {}
        for act in policy.findall('action'):
            notes = {el.attrib['key']: el.text for el in act.findall('annotate')}
            allow_active = act.findtext('defaults/allow_active')
            actions[act.attrib['id']] = (notes, allow_active)
            for tag in ('description', 'message'):
                self.assertEqual(BANNED_TERMS.findall(act.findtext(tag) or ''), [], act.attrib['id'])
        self.assertIn('org.lumenstep.restore.apply', actions)
        self.assertEqual(
            actions['org.lumenstep.restore.backup-setup'],
            ({
                'org.freedesktop.policykit.exec.path': '/usr/lib/lumenstep/restore/history',
                'org.freedesktop.policykit.exec.argv1': 'backup-setup',
            }, 'auth_admin_keep'),
        )
        self.assertEqual(
            actions['org.lumenstep.restore.backup-run'],
            ({
                'org.freedesktop.policykit.exec.path': '/usr/lib/lumenstep/restore/history',
                'org.freedesktop.policykit.exec.argv1': 'backup-run',
            }, 'yes'),
        )
        unit = (ROOT / 'restore' / 'systemd' / 'lumenstep-history.service').read_text(encoding='utf-8')
        self.assertIn('ExecStart=/usr/lib/lumenstep/restore/history backup-run --if-connected', unit)

    def test_caller_account_and_find_backup_device_and_auth_error(self):
        import importlib.util
        import importlib.machinery
        loader = importlib.machinery.SourceFileLoader('restore_history_mod', str(HISTORY_BIN))
        spec = importlib.util.spec_from_loader('restore_history_mod', loader)
        mod = importlib.util.module_from_spec(spec)
        loader.exec_module(mod)

        fake_lsblk = [{
            'path': '/dev/sdc', 'name': 'sdc', 'type': 'disk', 'rm': True, 'hotplug': True,
            'tran': 'usb', 'size': 1000000, 'mountpoints': [],
            'children': [{
                'path': '/dev/sdc1', 'name': 'sdc1', 'type': 'part', 'uuid': 'outer-luks-uuid',
                'fstype': 'crypto_luks', 'mountpoints': [],
                'children': [{
                    'path': '/dev/mapper/open1', 'name': 'open1', 'type': 'crypt',
                    'uuid': 'inner-btrfs-uuid', 'fstype': 'btrfs', 'mountpoints': [],
                }],
            }],
        }]
        with mock.patch.object(mod, '_lsblk_json', return_value=fake_lsblk):
            self.assertEqual(
                mod._find_backup_device({'uuid': 'outer-luks-uuid', 'luks_uuid': 'outer-luks-uuid'}),
                ('/dev/sdc1', '', True),
            )
            # Legacy inner-only UUID resolves directly to an already-unlocked mapper child.
            self.assertEqual(
                mod._find_backup_device({'uuid': 'inner-btrfs-uuid'}),
                ('/dev/mapper/open1', '', False),
            )
            self.assertTrue(mod._is_removable_block('/dev/mapper/open1'))
            self.assertTrue(mod._is_removable_block('/dev/sdc1'))
            self.assertFalse(mod._is_removable_block('/dev/nvme0n1p1'))

        # Root caller resolution honors PKEXEC_UID / SUDO_UID / LUMEN_CALLER_UID.
        fake_pw = mock.Mock(pw_uid=1000, pw_gid=1000, pw_name='maya', pw_dir=str(self.home))
        clean_env = {'PATH': os.environ['PATH'], 'PKEXEC_UID': '1000'}
        with mock.patch.dict(os.environ, clean_env, clear=True), \
             mock.patch.object(mod.os, 'geteuid', return_value=0), \
             mock.patch.object(mod.pwd, 'getpwuid', return_value=fake_pw), \
             mock.patch.object(mod.os, 'lstat', return_value=mock.Mock(st_uid=1000, st_mode=stat.S_IFDIR | 0o700)):
            self.assertEqual(mod._caller_account().pw_name, 'maya')
            self.assertEqual(mod._source_root(), Path(os.path.abspath(self.home)))
            self.assertEqual(mod._config_path(), Path(os.path.abspath(self.home)) / '.config/lumenstep/history.json')

        # Bad LUKS passphrase (exit code 2) emits code == 'auth'.
        self.config.parent.mkdir(parents=True, exist_ok=True)
        self.config.write_text(json.dumps({
            'local_enabled': True, 'excluded': [],
            'backup_drive': {
                'uuid': 'outer-luks-uuid', 'luks_uuid': 'outer-luks-uuid',
                'fs_uuid': 'inner-btrfs-uuid', 'name': 'SSD', 'encrypted': True,
                'device': '/dev/sdc1', 'last_backup': '',
            },
        }))
        env_no_fake = {k: v for k, v in os.environ.items() if k != 'LUMEN_BACKUP_HISTORY_DIR'}
        bad_open = subprocess.CompletedProcess(['cryptsetup'], 2, b'', b'No key available with this passphrase.\n')
        emitted = []
        with mock.patch.dict(os.environ, env_no_fake, clear=True), \
             mock.patch.object(mod.os, 'geteuid', return_value=0), \
             mock.patch.object(mod, '_lsblk_json', return_value=fake_lsblk), \
             mock.patch.object(mod, '_run', return_value=bad_open), \
             mock.patch.object(mod, 'emit', side_effect=lambda **kw: emitted.append(kw)), \
             mock.patch('sys.stdin', io.StringIO('{"password":"wrong"}\n')):
            with self.assertRaises(mod.HistoryError) as ctx:
                mod._cmd_backup_run(if_connected=False)
            self.assertEqual(ctx.exception.code, 'auth')


if __name__ == '__main__':
    unittest.main()
