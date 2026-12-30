# SPDX-License-Identifier: GPL-2.0-or-later
"""Unit tests for desktop/backups.py, system_info.py history_bytes, and lazy loading."""
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import textwrap
import threading
import time
import types
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import backup_secrets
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
            tmp = f"{{STATE}}.{{os.getpid()}}.tmp"
            with open(tmp, 'w', encoding='utf-8') as f:
                json.dump(data, f)
            os.replace(tmp, STATE)

        argv = sys.argv[1:]
        cmd = argv[0] if argv else 'status'
        stdin_raw = ''
        if cmd in ('backup-setup', 'backup-run'):
            stdin_raw = sys.stdin.read()
        with open(LOG, 'a', encoding='utf-8') as f:
            f.write(json.dumps({{"argv": argv, "stdin_present": bool(stdin_raw.strip()), "stdin": stdin_raw.strip()}}) + '\\n')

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
                "configured": True, "connected": True, "uuid": "uuid-t7",
                "luks_uuid": "uuid-t7", "fs_uuid": "uuid-t7-fs",
                "name": payload.get('name', 'LumenStep Backup'),
                "encrypted": bool(payload.get('encrypt', True)), "locked": True,
                "last_backup": "Just now", "used_bytes": 12000000000, "total_bytes": 1000000000000,
                "mount_path": ""
            }}
            write_state(st)
            print(json.dumps({{"event": "done", "uuid": "uuid-t7", "luks_uuid": "uuid-t7", "fs_uuid": "uuid-t7-fs"}}), flush=True)
        elif cmd == 'backup-run':
            payload = json.loads(stdin_raw or '{{}}') if stdin_raw.strip() else {{}}
            if payload.get('password') == 'wrong':
                print(json.dumps({{"event": "error", "error": "Unlock failed in cryptsetup LUKS2"}}), flush=True)
                sys.exit(1)
            if payload.get('password') == 'stale-pw':
                print(json.dumps({{"event": "failed", "code": "auth", "message": "That password did not unlock the backup drive."}}), flush=True)
                sys.exit(1)
            if st['backup_drive'].get('locked') and not payload.get('password'):
                print(json.dumps({{"event": "failed", "code": "locked", "message": "Unlock your backup drive before backing up."}}), flush=True)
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
        self.old_secrets_env = os.environ.get('LUMEN_BACKUP_SECRETS_TEST')
        os.environ['LUMEN_HISTORY_HELPER'] = str(self.helper)
        os.environ['LUMEN_BACKUP_SECRETS_TEST'] = str(self.root / 'test-secrets.json')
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
        if self.old_secrets_env is None:
            os.environ.pop('LUMEN_BACKUP_SECRETS_TEST', None)
        else:
            os.environ['LUMEN_BACKUP_SECRETS_TEST'] = self.old_secrets_env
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
        self.assertNotIn('import backup_secrets', top_level)
        self.assertIn('def _ensure_backups(', src)
        self.assertIn('def _has_paired_backup_drive(', src)
        self.assertIn('backups=22', src)

    def test_backup_secrets_stores_and_keyring_contract(self):
        # Whitespace-preserving validation; rejects control chars/newlines/empty.
        self.assertEqual(backup_secrets.clean('  spaced pass  '), '  spaced pass  ')
        for bad in ('', 'line1\nline2', 'a\rb', 'a\x00b', 'x' * 513):
            with self.assertRaises(backup_secrets.SecretError):
                backup_secrets.clean(bad)

        mem = backup_secrets.MemoryStore()
        self.assertTrue(mem.put('u1', '  pw  '))
        self.assertEqual(mem.get('u1'), '  pw  ')
        mem.drop('u1')
        self.assertEqual(mem.get('u1'), '')

        secret_file = self.root / 'secrets.json'
        fstore = backup_secrets.FileStore(secret_file)
        self.assertTrue(fstore.put('u1', 'disk-pw-1'))
        self.assertEqual(stat.S_IMODE(secret_file.stat().st_mode), 0o600)
        self.assertEqual(backup_secrets.FileStore(secret_file).get('u1'), 'disk-pw-1')
        fstore.drop('u1')
        self.assertEqual(backup_secrets.FileStore(secret_file).get('u1'), '')

        # Mock secretstorage to verify background get() never creates/prompts keyring.
        items = {}
        state = {'locked': True, 'get_default_called': 0, 'unlock_called': 0}

        class FakeItem:
            def __init__(self, attrs, secret):
                self._attrs = attrs
                self._secret = secret

            def get_secret(self):
                return self._secret

            def delete(self):
                items.pop(self._attrs['drive_uuid'], None)

        class FakeCollection:
            def __init__(self, _bus):
                pass

            def is_locked(self):
                return state['locked']

            def unlock(self):
                state['unlock_called'] += 1
                state['locked'] = False
                return False

            def search_items(self, attrs):
                uid = attrs.get('drive_uuid')
                return [items[uid]] if uid in items else []

            def create_item(self, _label, attrs, secret, replace=True):
                items[attrs['drive_uuid']] = FakeItem(attrs, secret)

        class FakeBus:
            def close(self):
                pass

        fake_mod = types.SimpleNamespace(
            dbus_init=lambda: FakeBus(),
            Collection=FakeCollection,
            get_default_collection=lambda bus: (state.__setitem__('get_default_called', state['get_default_called'] + 1) or FakeCollection(bus)),
            exceptions=types.SimpleNamespace(ItemNotFoundException=KeyError),
        )
        with mock.patch.dict(sys.modules, {'secretstorage': fake_mod}):
            ks = backup_secrets.KeyringStore()
            # Locked keyring: background read returns '' without prompting/unlocking/caching.
            self.assertEqual(ks.get('u1'), '')
            self.assertEqual(state['get_default_called'], 0)
            self.assertEqual(state['unlock_called'], 0)
            # Saving unlocks via get_default_collection and caches secret.
            self.assertTrue(ks.put('u1', 'keyring-pw', label='LumenStep Backup (Desk)'))
            self.assertEqual(state['get_default_called'], 1)
            self.assertEqual(ks.get('u1'), 'keyring-pw')
            # Fresh KeyringStore reads without prompting once unlocked.
            ks2 = backup_secrets.KeyringStore()
            self.assertEqual(ks2.get('u1'), 'keyring-pw')
            self.assertEqual(state['get_default_called'], 1)
            ks2.drop('u1')
            self.assertEqual(ks2.get('u1'), '')

    def test_keyring_save_autounlock_stale_drop_and_forget(self):
        secrets = backup_secrets.MemoryStore()
        posted = []
        cfg = self.root / 'history.json'
        svc = backups.BackupsService(
            secrets=secrets,
            config_path=cfg,
            state_home=self.root / 'state',
            notify=lambda key, **kw: posted.append((key, kw)),
        )
        self._run_sync(lambda cb: svc.setup_drive(
            device='/dev/sdb', name='Desk Backup', encrypt=True, password='SuperSecret!42', on_done=cb,
        ))
        self.assertEqual(secrets.get('uuid-t7'), 'SuperSecret!42')
        self.assertTrue(svc.snapshot()['backup_drive']['password_saved'])
        self.assertTrue(svc.snapshot()['backup_drive']['locked'])

        # Auto-unlock runs backup-run with saved password on stdin and zero explicit password.
        self._run_sync(lambda cb: svc.run_backup(manual=True, on_done=cb))
        run_calls = [c for c in self._read_calls() if c['argv'] == ['backup-run']]
        self.assertEqual(json.loads(run_calls[-1]['stdin']), {'password': 'SuperSecret!42'})

        # Stale saved password rejected on background run -> dropped, one calm notice, no red UI error.
        secrets.put('uuid-t7', 'stale-pw')
        self._run_sync(lambda cb: svc.run_backup(manual=False, on_done=cb))
        self.assertEqual(secrets.get('uuid-t7'), '')
        self.assertEqual(svc.snapshot()['error'], '')
        self.assertEqual([k for k, _ in posted], [backups.UNLOCK_KEY])
        # Calling again while still plugged in does not spam duplicate unlock notices.
        self._run_sync(lambda cb: svc.run_backup(manual=False, on_done=cb))
        self.assertEqual([k for k, _ in posted], [backups.UNLOCK_KEY])

        # Forgetting drive drops saved password.
        secrets.put('uuid-t7', 'again-pw')
        self._run_sync(lambda cb: svc.forget_drive(on_done=cb))
        self.assertEqual(secrets.get('uuid-t7'), '')

    def test_hotplug_login_reminder_hourly_and_battery_resume(self):
        now = datetime(2026, 12, 29, 12, 0, tzinfo=timezone.utc)
        old_backup = (now - timedelta(days=15)).isoformat().replace('+00:00', 'Z')
        cfg = self.root / 'history.json'
        cfg.write_text(json.dumps({
            'local_enabled': True, 'excluded': [],
            'backup_drive': {
                'uuid': 'uuid-t7', 'luks_uuid': 'uuid-t7', 'fs_uuid': 'uuid-t7-fs',
                'name': 'Travel SSD', 'encrypted': True, 'last_backup': old_backup,
            },
        }), encoding='utf-8')
        secrets = backup_secrets.MemoryStore()
        secrets.put('uuid-t7', 'SuperSecret!42')
        posted, cleared = [], []
        saver = [False]
        mono = [10.0]

        # Seed fake helper state as configured + locked.
        self.state_file.write_text(json.dumps({
            'event': 'status', 'available': True, 'filesystem': 'btrfs', 'local_enabled': True,
            'snapshot_count': 2, 'oldest': 'Nov 1', 'latest': '20m ago', 'history_bytes': 1000,
            'free_bytes': 50000, 'total_bytes': 100000, 'excluded': [], 'auto_excluded': [],
            'scrub': {'state': 'healthy', 'checked': 'Dec 28', 'errors': 0},
            'backup_drive': {
                'configured': True, 'connected': True, 'uuid': 'uuid-t7',
                'luks_uuid': 'uuid-t7', 'fs_uuid': 'uuid-t7-fs',
                'name': 'Travel SSD', 'encrypted': True, 'locked': True,
                'last_backup': old_backup, 'used_bytes': 0, 'total_bytes': 100000, 'mount_path': '',
            },
            'removable_drives': [],
        }), encoding='utf-8')

        svc = backups.BackupsService(
            secrets=secrets,
            config_path=cfg,
            state_home=self.root / 'state',
            is_battery_saver=lambda: saver[0],
            now_fn=lambda: now,
            mono_fn=lambda: mono[0],
            hotplug_debounce_ms=0,
            notify=lambda key, **kw: posted.append((key, kw)),
            clear_notify=lambda key: cleared.append(key),
        )
        # 1. Login unplugged -> fires 14-day overdue reminder with ZERO helper calls!
        svc.handle_managed_objects({})
        self.assertEqual([k for k, _ in posted], [backups.REMINDER_KEY])
        self.assertEqual(self._read_calls(), [])
        self.assertEqual(svc._hourly_source, 0)

        # 2. Inner unlocked mapper child MUST be ignored.
        svc.handle_udisks_added('/org/freedesktop/UDisks2/block_devices/dm_0', {
            backups.UDISKS_BLOCK: {'IdUUID': 'uuid-t7-fs', 'CryptoBackingDevice': '/org/freedesktop/UDisks2/block_devices/sdb1'},
        })
        self.assertFalse(svc._drive_present_on_bus)
        self.assertEqual(self._read_calls(), [])

        # 3. Outer LUKS partition plugged in while Battery Saver is ON -> defers auto-backup.
        saver[0] = True
        svc.handle_udisks_added('/org/freedesktop/UDisks2/block_devices/sdb1', {
            backups.UDISKS_BLOCK: {'IdUUID': 'uuid-t7', 'CryptoBackingDevice': '/'},
        })
        self.assertTrue(svc._drive_present_on_bus)
        self.assertTrue(svc._pending_battery_resume)
        self.assertIn(backups.REMINDER_KEY, cleared)
        self.assertEqual(self._read_calls(), [])

        # 4. Turning Battery Saver off resumes auto-backup while plugged in.
        saver[0] = False
        svc.handle_battery_saver_changed()
        deadline = time.monotonic() + 5.0
        while not any(c['argv'] == ['backup-run'] for c in self._read_calls()) and time.monotonic() < deadline:
            time.sleep(0.02)
        while svc._is_in_job() and time.monotonic() < deadline:
            time.sleep(0.02)
        self.assertTrue(any(c['argv'] == ['backup-run'] for c in self._read_calls()))
        mono[0] += 10.0

        # 5. Hourly tick runs while connected.
        before = len([c for c in self._read_calls() if c['argv'] == ['backup-run']])
        self.assertTrue(svc.handle_hourly_tick())
        while len([c for c in self._read_calls() if c['argv'] == ['backup-run']]) <= before and time.monotonic() < deadline:
            time.sleep(0.02)
        while svc._is_in_job() and time.monotonic() < deadline:
            time.sleep(0.02)

        # 6. Unplug stops hourly timer and prevents further hourly ticks.
        svc.handle_udisks_removed('/org/freedesktop/UDisks2/block_devices/sdb1', [backups.UDISKS_BLOCK])
        self.assertFalse(svc._drive_present_on_bus)
        self.assertEqual(svc._hourly_source, 0)
        self.assertFalse(svc.handle_hourly_tick())

        # 7. Delayed PropertiesChanged announcing IdUUID also triggers hotplug backup.
        mono[0] += 10.0
        before2 = len([c for c in self._read_calls() if c['argv'] == ['backup-run']])
        svc.handle_udisks_properties_changed(
            '/org/freedesktop/UDisks2/block_devices/sdc1',
            backups.UDISKS_BLOCK,
            {'IdUUID': 'uuid-t7'},
        )
        while len([c for c in self._read_calls() if c['argv'] == ['backup-run']]) <= before2 and time.monotonic() < deadline:
            time.sleep(0.02)
        while svc._is_in_job() and time.monotonic() < deadline:
            time.sleep(0.02)
        self.assertGreater(len([c for c in self._read_calls() if c['argv'] == ['backup-run']]), before2)
        svc.shutdown()

    def test_live_udisks_dbus_hotplug_wire(self):
        if backups.Gio is None or not shutil.which('dbus-daemon'):
            self.skipTest('requires PyGObject and dbus-daemon')
        from gi.repository import Gio, GLib
        bus_proc = subprocess.Popen(['dbus-daemon', '--session', '--nofork', '--print-address'],
                                    stdout=subprocess.PIPE, text=True)
        self.addCleanup(bus_proc.wait)
        self.addCleanup(bus_proc.stdout.close)
        self.addCleanup(bus_proc.kill)
        addr = bus_proc.stdout.readline().strip()
        flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
        srv = Gio.DBusConnection.new_for_address_sync(addr, flags, None, None)
        cli = Gio.DBusConnection.new_for_address_sync(addr, flags, None, None)
        self.addCleanup(srv.close_sync, None)
        self.addCleanup(cli.close_sync, None)

        xml = (
            '<node><interface name="org.freedesktop.DBus.ObjectManager">'
            '<method name="GetManagedObjects"><arg direction="out" type="a{oa{sa{sv}}}"/></method>'
            '</interface></node>'
        )
        info = Gio.DBusNodeInfo.new_for_xml(xml).interfaces[0]

        def on_call(_c, _s, _p, _i, method, _params, inv):
            if method == 'GetManagedObjects':
                inv.return_value(GLib.Variant('(a{oa{sa{sv}}})', ({},)))

        srv.register_object(backups.UDISKS_ROOT, info, on_call, None, None)
        srv.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'RequestName',
                      GLib.Variant('(su)', (backups.UDISKS_BUS, 0)), None, 0, -1, None)

        cfg = self.root / 'history.json'
        now = datetime(2026, 12, 29, 12, 0, tzinfo=timezone.utc)
        old_backup = (now - timedelta(days=20)).isoformat().replace('+00:00', 'Z')
        cfg.write_text(json.dumps({
            'local_enabled': True, 'excluded': [],
            'backup_drive': {
                'uuid': 'uuid-t7', 'luks_uuid': 'uuid-t7', 'fs_uuid': 'uuid-t7-fs',
                'name': 'Wire SSD', 'encrypted': True, 'last_backup': old_backup,
            },
        }), encoding='utf-8')
        secrets = backup_secrets.MemoryStore()
        secrets.put('uuid-t7', 'SuperSecret!42')
        self.state_file.write_text(json.dumps({
            'event': 'status', 'available': True, 'filesystem': 'btrfs', 'local_enabled': True,
            'snapshot_count': 2, 'oldest': 'Nov 1', 'latest': '20m ago', 'history_bytes': 1000,
            'free_bytes': 50000, 'total_bytes': 100000, 'excluded': [], 'auto_excluded': [],
            'scrub': {'state': 'healthy', 'checked': 'Dec 28', 'errors': 0},
            'backup_drive': {
                'configured': True, 'connected': True, 'uuid': 'uuid-t7',
                'luks_uuid': 'uuid-t7', 'fs_uuid': 'uuid-t7-fs',
                'name': 'Wire SSD', 'encrypted': True, 'locked': True,
                'last_backup': old_backup, 'used_bytes': 0, 'total_bytes': 100000, 'mount_path': '',
            },
            'removable_drives': [],
        }), encoding='utf-8')
        posted, cleared = [], []
        svc = backups.BackupsService(
            secrets=secrets, config_path=cfg, state_home=self.root / 'state',
            system_bus=cli, now_fn=lambda: now, hotplug_debounce_ms=20,
            notify=lambda key, **kw: posted.append(key),
            clear_notify=lambda key: cleared.append(key),
        )
        self.addCleanup(svc.shutdown)
        svc.start_monitoring()

        def spin_until(pred, timeout=5.0):
            ctx = GLib.MainContext.default()
            end = time.monotonic() + timeout
            while not pred() and time.monotonic() < end:
                ctx.iteration(False) or time.sleep(0.01)
            self.assertTrue(pred())

        spin_until(lambda: backups.REMINDER_KEY in posted)
        # Emit InterfacesAdded for outer LUKS partition -> clears reminder and auto-runs backup-run.
        srv.emit_signal(
            None, backups.UDISKS_ROOT, backups.OBJECT_MANAGER, 'InterfacesAdded',
            GLib.Variant('(oa{sa{sv}})', (
                '/org/freedesktop/UDisks2/block_devices/sdb1',
                {backups.UDISKS_BLOCK: {
                    'IdUUID': GLib.Variant('s', 'uuid-t7'),
                    'CryptoBackingDevice': GLib.Variant('o', '/'),
                }},
            )),
        )
        spin_until(lambda: any(c['argv'] == ['backup-run'] for c in self._read_calls()))
        spin_until(lambda: not svc._is_in_job())
        self.assertIn(backups.REMINDER_KEY, cleared)
        # Emit InterfacesRemoved -> clears presence and stops hourly timer.
        srv.emit_signal(
            None, backups.UDISKS_ROOT, backups.OBJECT_MANAGER, 'InterfacesRemoved',
            GLib.Variant('(oas)', ('/org/freedesktop/UDisks2/block_devices/sdb1', [backups.UDISKS_BLOCK])),
        )
        spin_until(lambda: not svc._drive_present_on_bus)
        self.assertEqual(svc._hourly_source, 0)

    def test_settings_setup_backup_watcher_personal_mode(self):
        if backups.Gio is None:
            self.skipTest('requires PyGObject')
        import settings
        cfg = self.root / 'history.json'
        cfg.write_text(json.dumps({
            'local_enabled': True, 'excluded': [],
            'backup_drive': {'uuid': 'uuid-personal', 'name': 'Desk SSD', 'encrypted': True},
        }), encoding='utf-8')
        env = dict(os.environ)
        env['LUMEN_HISTORY_CONFIG'] = str(cfg)
        env['LUMEN_PERSONAL'] = '1'
        env.pop('LUMEN_SESSION_TEST', None)
        env.pop('LUMEN_BACKUP_WATCH_TEST', None)
        s = settings.Settings.__new__(settings.Settings)
        s._backup_cfg_monitor = None
        s._backup_watch_timer = 0
        s._backup_watch_closed = False
        s.backups_service = None
        with mock.patch.dict(os.environ, env, clear=True), \
             mock.patch.object(settings, 'PERSONAL', True), \
             mock.patch.object(settings, 'TEST', False):
            s._setup_backup_watcher()
            try:
                self.assertNotEqual(s._backup_watch_timer, 0)
            finally:
                s.shutdown_backups()


if __name__ == '__main__':
    unittest.main()
