# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for desktop/backups.py, system_info.py history_bytes, and lazy loading."""
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import stat
import sys
import tempfile
import textwrap
import threading
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import backups
import system_info


class FakeActivities:
    def __init__(self):
        self.items = {}
        self.history = []

    def set_local(self, item_id, **kwargs):
        self.items[item_id] = kwargs
        self.history.append(('set', item_id, kwargs.get('status'), kwargs.get('completed'), kwargs.get('total')))

    def drop_local(self, item_id):
        self.items.pop(item_id, None)
        self.history.append(('drop', item_id))


def make_fake_helper(directory: Path, log_path: Path, state_path: Path) -> Path:
    script = directory / 'fake-history'
    script.write_text(textwrap.dedent(f"""\
        #!/usr/bin/env python3
        import json, os, sys, time
        LOG = {str(log_path)!r}
        STATE = {str(state_path)!r}

        def read_state():
            if os.path.exists(STATE):
                with open(STATE, 'r', encoding='utf-8') as f:
                    return json.load(f)
            return {{
                "event": "status",
                "available": True,
                "filesystem": "btrfs",
                "local_enabled": True,
                "snapshot_count": 18,
                "oldest": "Nov 29",
                "latest": "20m ago",
                "history_bytes": 2800000000,
                "free_bytes": 120000000000,
                "total_bytes": 500000000000,
                "excluded": ["/home/user/Downloads"],
                "auto_excluded": ["Caches", "Trash", "Containers", "Downloaded AI models", "Virtual machines"],
                "scrub": {{"state": "healthy", "checked": "Dec 28", "errors": 0}},
                "backup_drive": {{
                    "configured": False, "connected": False, "uuid": "", "name": "",
                    "encrypted": False, "locked": False, "last_backup": "",
                    "used_bytes": 0, "total_bytes": 0, "mount_path": ""
                }},
                "removable_drives": [
                    {{"device": "/dev/sdb", "name": "Samsung T7", "size_bytes": 1000000000000, "volumes": ["Ventoy"]}},
                    {{"device": "/dev/nvme0n1", "name": "Internal NVMe", "size_bytes": 512000000000, "internal": True, "volumes": ["/"]}},
                ],
            }}

        def write_state(data):
            with open(STATE, 'w', encoding='utf-8') as f:
                json.dump(data, f)

        argv = sys.argv[1:]
        cmd = argv[0] if argv else 'status'
        stdin_raw = ''
        if cmd in ('backup-setup', 'backup-run'):
            stdin_raw = sys.stdin.read()
        with open(LOG, 'a', encoding='utf-8') as f:
            f.write(json.dumps({{"argv": argv, "stdin_present": bool(stdin_raw.strip())}}) + '\\n')

        st = read_state()
        if cmd == 'status':
            print(json.dumps(st), flush=True)
        elif cmd == 'set-enabled':
            st['local_enabled'] = (len(argv) > 1 and argv[1] == 'true')
            write_state(st)
            print(json.dumps(st), flush=True)
        elif cmd == 'create':
            st['snapshot_count'] += 1
            write_state(st)
            print(json.dumps({{"event": "created", "snapshot": {{"id": "m1"}}}}), flush=True)
        elif cmd == 'add-excluded':
            path = argv[1]
            if path not in st['excluded']:
                st['excluded'].append(path)
            write_state(st)
            print(json.dumps(st), flush=True)
        elif cmd == 'remove-excluded':
            path = argv[1]
            st['excluded'] = [p for p in st['excluded'] if p != path]
            write_state(st)
            print(json.dumps(st), flush=True)
        elif cmd == 'thin':
            st['snapshot_count'] = max(1, st['snapshot_count'] - 4)
            st['history_bytes'] = 900000000
            write_state(st)
            print(json.dumps({{"event": "thinned", "removed": 4, "freed_bytes": 1900000000}}), flush=True)
        elif cmd == 'backup-setup':
            payload = json.loads(stdin_raw or '{{}}')
            assert payload.get('device') == '/dev/sdb'
            assert payload.get('password') == 'SuperSecret!42'
            print(json.dumps({{"event": "progress", "phase": "Formatting drive…", "completed": 40, "total": 100}}), flush=True)
            print(json.dumps({{"event": "progress", "phase": "Encrypting backup…", "completed": 85, "total": 100}}), flush=True)
            st['backup_drive'] = {{
                "configured": True, "connected": True, "uuid": "uuid-t7", "name": payload.get('name', 'LumenStep Backup'),
                "encrypted": bool(payload.get('encrypt', True)), "locked": False,
                "last_backup": "Just now", "used_bytes": 12000000000, "total_bytes": 1000000000000,
                "mount_path": "/run/media/user/backup"
            }}
            write_state(st)
            print(json.dumps({{"event": "done"}}), flush=True)
        elif cmd == 'backup-run':
            payload = json.loads(stdin_raw or '{{}}') if stdin_raw.strip() else {{}}
            if payload.get('password') == 'wrong':
                print(json.dumps({{"event": "error", "error": "Unlock failed in cryptsetup LUKS2"}}), flush=True)
                sys.exit(1)
            print(json.dumps({{"event": "progress", "message": "Copying changes…", "completed": 50, "total": 100}}), flush=True)
            st['backup_drive']['last_backup'] = "2026-12-29T12:00:00Z"
            write_state(st)
            print(json.dumps({{"event": "done", "last_backup": "2026-12-29T12:00:00Z"}}), flush=True)
        elif cmd == 'backup-forget':
            st['backup_drive'] = {{
                "configured": False, "connected": False, "uuid": "", "name": "",
                "encrypted": False, "locked": False, "last_backup": "",
                "used_bytes": 0, "total_bytes": 0, "mount_path": ""
            }}
            write_state(st)
            print(json.dumps(st), flush=True)
        else:
            print(json.dumps({{"event": "error", "error": "Unknown command"}}), flush=True)
            sys.exit(2)
    """), encoding='utf-8')
    script.chmod(script.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return script


class BackupsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.log = self.root / 'calls.jsonl'
        self.state_file = self.root / 'state.json'
        self.helper = make_fake_helper(self.root, self.log, self.state_file)
        self.old_helper = os.environ.get('LUMEN_HISTORY_HELPER')
        self.old_hist_env = os.environ.get('LUMEN_TEST_HISTORY_BYTES')
        os.environ['LUMEN_HISTORY_HELPER'] = str(self.helper)
        os.environ.pop('LUMEN_TEST_HISTORY_BYTES', None)

    def tearDown(self):
        if self.old_helper is None:
            os.environ.pop('LUMEN_HISTORY_HELPER', None)
        else:
            os.environ['LUMEN_HISTORY_HELPER'] = self.old_helper
        if self.old_hist_env is None:
            os.environ.pop('LUMEN_TEST_HISTORY_BYTES', None)
        else:
            os.environ['LUMEN_TEST_HISTORY_BYTES'] = self.old_hist_env
        self.tmp.cleanup()

    def _run_sync(self, fn):
        done = threading.Event()
        fn(lambda: done.set())
        self.assertTrue(done.wait(timeout=5.0), 'background helper call timed out')

    def _read_calls(self):
        if not self.log.exists():
            return []
        return [json.loads(line) for line in self.log.read_text(encoding='utf-8').splitlines() if line.strip()]

    def test_status_parsing_and_removable_filter(self):
        svc = backups.BackupsService(state_home=self.root / 'state')
        self._run_sync(lambda cb: svc.refresh(on_done=cb))
        snap = svc.snapshot()
        self.assertTrue(snap['available'])
        self.assertTrue(snap['local_enabled'])
        self.assertEqual(snap['snapshot_count'], 18)
        self.assertEqual(snap['history_bytes'], 2800000000)
        # Internal NVMe drive must never appear.
        devices = [d['device'] for d in snap['removable_drives']]
        self.assertEqual(devices, ['/dev/sdb'])

    def test_filter_removable_respects_sysfs_and_mounts(self):
        sysfs = self.root / 'sys_block'
        (sysfs / 'sdc').mkdir(parents=True)
        (sysfs / 'sdc' / 'removable').write_text('0\n', encoding='utf-8')
        (sysfs / 'sdd').mkdir(parents=True)
        (sysfs / 'sdd' / 'removable').write_text('1\n', encoding='utf-8')
        mounts = self.root / 'mounts'
        mounts.write_text('/dev/sde1 /home btrfs rw 0 0\n/dev/sdf1 /run/media/u/usb ext4 rw 0 0\n', encoding='utf-8')
        filtered = backups.filter_removable_drives([
            {'device': '/dev/sdc', 'name': 'Fixed SATA', 'size_bytes': 1000, 'volumes': []},
            {'device': '/dev/sdd', 'name': 'USB Key', 'size_bytes': 2000, 'volumes': ['Data']},
            {'device': '/dev/sde', 'name': 'Home Disk', 'size_bytes': 3000, 'volumes': []},
            {'device': '/dev/sdf', 'name': 'USB Drive', 'size_bytes': 4000, 'volumes': ['Backup']},
            {'device': 'sdb', 'name': 'Bad Path', 'size_bytes': 5000, 'volumes': []},
        ], sysfs=sysfs, proc_mounts=mounts)
        self.assertEqual([d['device'] for d in filtered], ['/dev/sdd', '/dev/sdf'])

    def test_fallback_when_helper_missing(self):
        os.environ['LUMEN_HISTORY_HELPER'] = str(self.root / 'does-not-exist')
        svc = backups.BackupsService(personal=False, state_home=self.root / 'state')
        self._run_sync(lambda cb: svc.refresh(on_done=cb))
        snap = svc.snapshot()
        self.assertFalse(snap['available'])
        self.assertIn('Preview', snap['reason'])
        self.assertEqual(snap['removable_drives'], [])

    def test_setup_drive_password_only_on_stdin_and_streams_progress(self):
        acts = FakeActivities()
        svc = backups.BackupsService(activities=acts, state_home=self.root / 'state')
        self._run_sync(lambda cb: svc.setup_drive(
            device='/dev/sdb',
            name='Desk Backup',
            encrypt=True,
            password='SuperSecret!42',
            on_done=cb,
        ))
        calls = self._read_calls()
        # Verify password never appears in any argv.
        for call in calls:
            joined = ' '.join(call['argv'])
            self.assertNotIn('SuperSecret!42', joined)
            self.assertNotIn('password', joined.lower())
        setup_calls = [c for c in calls if c['argv'][0] == 'backup-setup']
        self.assertEqual(len(setup_calls), 1)
        self.assertTrue(setup_calls[0]['stdin_present'])
        self.assertTrue(any(h[0] == 'set' and h[3] == 85 for h in acts.history))
        self.assertTrue(any(h[0] == 'drop' for h in acts.history))
        snap = svc.snapshot()
        self.assertTrue(snap['backup_drive']['configured'])
        self.assertEqual(snap['backup_drive']['name'], 'Desk Backup')

    def test_setup_drive_rejects_internal_on_revalidation(self):
        svc = backups.BackupsService(state_home=self.root / 'state')
        self._run_sync(lambda cb: svc.setup_drive(
            device='/dev/nvme0n1',
            name='Oops',
            encrypt=True,
            password='SuperSecret!42',
            on_done=cb,
        ))
        calls = self._read_calls()
        self.assertFalse(any(c['argv'][0] == 'backup-setup' for c in calls))
        self.assertIn('removable', svc.snapshot()['error'].lower())

    def test_sanitizes_banned_terms_in_helper_errors(self):
        svc = backups.BackupsService(state_home=self.root / 'state')
        self._run_sync(lambda cb: svc.run_backup(password='wrong', manual=True, on_done=cb))
        err = svc.snapshot()['error']
        self.assertTrue(err)
        self.assertNotIn('cryptsetup', err.lower())
        self.assertNotIn('luks', err.lower())

    def test_battery_saver_pauses_automatic_only(self):
        svc = backups.BackupsService(
            is_battery_saver=lambda: True,
            state_home=self.root / 'state',
        )
        started_auto = svc.run_backup(manual=False)
        self.assertFalse(started_auto)
        self.assertTrue(svc.snapshot()['paused_battery_saver'])
        self.assertEqual(self._read_calls(), [])

        self._run_sync(lambda cb: svc.run_backup(manual=True, on_done=cb))
        self.assertTrue(any(c['argv'][0] == 'backup-run' for c in self._read_calls()))

    def test_14_day_single_reminder_dedup_and_reset(self):
        now = datetime(2026, 12, 29, 12, 0, tzinfo=timezone.utc)
        old_backup = (now - timedelta(days=15)).isoformat().replace('+00:00', 'Z')
        recent_backup = (now - timedelta(days=2)).isoformat().replace('+00:00', 'Z')
        posted = []
        cleared = []
        svc = backups.BackupsService(
            state_home=self.root / 'state',
            now_fn=lambda: now,
            notify=lambda key, **kw: posted.append((key, kw)),
            clear_notify=lambda key: cleared.append(key),
        )
        drive_overdue = {
            'configured': True, 'connected': False, 'uuid': 'u1',
            'name': 'Travel SSD', 'last_backup': old_backup,
        }
        self.assertTrue(svc.check_reminder(drive_overdue))
        self.assertEqual(len(posted), 1)
        # Calling again for the same overdue backup must not spam a second notice.
        self.assertFalse(svc.check_reminder(drive_overdue))
        self.assertEqual(len(posted), 1)

        # Reconnecting clears the notice and resets dedup state.
        drive_connected = dict(drive_overdue, connected=True)
        self.assertFalse(svc.check_reminder(drive_connected))
        self.assertEqual(len(cleared), 1)

        # Disconnecting after a recent backup (< 14 days) must not notify.
        drive_recent = dict(drive_overdue, last_backup=recent_backup)
        self.assertFalse(svc.check_reminder(drive_recent))
        self.assertEqual(len(posted), 1)

    def test_system_info_history_bytes(self):
        # Reads from helper when env override is unset.
        info = system_info.read_system_info(personal=False, root_path='/')
        self.assertEqual(info['history_bytes'], 2800000000)
        self.assertEqual(info['historySummary'], 'Saved history · 2.8 GB reclaimable')
        self.assertIn('Saved History: 2.8 GB reclaimable', info['copyText'])

        # Honors LUMEN_TEST_HISTORY_BYTES override.
        os.environ['LUMEN_TEST_HISTORY_BYTES'] = '5400000000'
        info_override = system_info.read_system_info(personal=False, root_path='/')
        self.assertEqual(info_override['history_bytes'], 5400000000)
        self.assertEqual(info_override['historySummary'], 'Saved history · 5.4 GB reclaimable')

        # Returns 0 cleanly when helper is missing.
        os.environ['LUMEN_TEST_HISTORY_BYTES'] = ''
        os.environ['LUMEN_HISTORY_HELPER'] = str(self.root / 'missing')
        info_missing = system_info.read_system_info(personal=False, root_path='/')
        self.assertEqual(info_missing['history_bytes'], 0)
        self.assertEqual(info_missing['historySummary'], '')

    def test_settings_imports_backups_lazily(self):
        src = (Path(__file__).resolve().parent / 'settings.py').read_text(encoding='utf-8')
        top_level = '\n'.join(
            line for line in src.splitlines()[:80]
            if not line.startswith((' ', '\t'))
        )
        self.assertNotIn('import backups', top_level)
        self.assertNotIn('from backups', top_level)
        self.assertIn('def _ensure_backups(', src)
        self.assertIn('backups=22', src)


if __name__ == '__main__':
    unittest.main()
