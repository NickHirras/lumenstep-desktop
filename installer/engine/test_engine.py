# SPDX-License-Identifier: GPL-2.0-or-later
"""Checks the engine's closer look at other systems, against scratch image
files. No drive is read, and every look must leave its image as it found it.

    python3 -B -m unittest installer/engine/test_engine.py

Needs ntfs-3g and e2fsprogs on this machine; without them the checks are
skipped. The ISO build runs them inside the live system, where they must run.
"""
import contextlib
import hashlib
import importlib.machinery
import importlib.util
import io
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
os.environ['PATH'] += ':/usr/sbin:/sbin'
loader = importlib.machinery.SourceFileLoader('lumenstep_engine', str(HERE / 'engine'))
spec = importlib.util.spec_from_loader(loader.name, loader)
engine = importlib.util.module_from_spec(spec)
loader.exec_module(engine)

TOOLS = ('mkntfs', 'ntfscp', 'ntfscat', 'ntfsls', 'ntfsresize', 'ntfs-3g.probe', 'ntfsfix', 'mke2fs', 'dumpe2fs', 'debugfs',
         'mkswap', 'blkid')
MISSING = [tool for tool in TOOLS if not shutil.which(tool)]
if MISSING and os.environ.get('LUMEN_ENGINE_TOOLS') == 'required':
    raise SystemExit('The live system lacks ' + ' '.join(MISSING))
PAGE = os.sysconf('SC_PAGE_SIZE')


class Refused(Exception):
    pass


def quiet(*command):
    subprocess.run(command, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


class PlatformSafety(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.tree = Path(scratch.name) / 'base'
        self.compatible = self.tree / 'compatible'
        self.enterContext(mock.patch.object(engine, 'DEVICE_TREE', str(self.tree)))

    def blocked(self, action, code, request=None):
        output = io.StringIO()
        with (mock.patch.object(engine.sys, 'argv', ['engine', action]),
              mock.patch.object(engine.sys, 'stdin', io.StringIO(json.dumps(request))),
              mock.patch.object(engine.os, 'geteuid', return_value=0),
              mock.patch.object(engine, 'live', return_value=True),
              mock.patch.object(engine.os.path, 'isdir', return_value=True),
              mock.patch.object(engine.os, 'makedirs') as state,
              mock.patch.object(engine, 'only_one') as lock,
              mock.patch.object(engine.subprocess, 'Popen') as launch,
              mock.patch.object(engine, 'look') as disk_tool,
              contextlib.redirect_stdout(output)):
            with self.assertRaises(SystemExit) as stopped:
                engine.main()
            self.assertEqual(stopped.exception.code, 1)
        report = json.loads(output.getvalue())
        self.assertEqual((report['event'], report['code'], report['drive']), ('failed', code, 'untouched'))
        for later_step in (state, lock, launch, disk_tool):
            later_step.assert_not_called()

    def test_apple_silicon_blocks_probe_and_both_install_modes(self):
        self.tree.mkdir()
        for compatible in (b'apple,j274\0apple,t8103\0apple,arm-platform\0',
                           b'vendor,board\0apple,t8112\0'):
            self.compatible.write_bytes(compatible)
            with self.subTest(compatible=compatible):
                self.blocked('probe', 'apple-silicon')
                for mode in ('erase', 'beside'):
                    self.blocked('install', 'apple-silicon', {'action': 'install', 'mode': mode})

    def test_absent_tree_and_other_platforms_pass(self):
        engine.check_platform()
        self.tree.mkdir()
        self.compatible.write_bytes(b'linux,dummy-virt\0')
        engine.check_platform()

    def test_unusable_tree_blocks_install(self):
        self.tree.mkdir()
        request = {'action': 'install', 'mode': 'erase'}
        self.blocked('install', 'platform-unreadable', request)
        for value in (b'', b'vendor,board'):
            self.compatible.write_bytes(value)
            self.blocked('install', 'platform-unreadable', request)


@unittest.skipIf(MISSING, 'needs ' + ' '.join(MISSING))
class CloserLook(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)
        self.count = 0

    def image(self, megabytes=64):
        self.count += 1
        path = os.path.join(self.scratch.name, f'volume{self.count}.img')
        with open(path, 'wb') as file:
            file.truncate(megabytes << 20)
        return path

    def windows(self, files=(), hibernation=None):
        """An NTFS image. The hibernation file goes in last: once it says
        Windows is asleep, ntfs-3g itself refuses to write another file."""
        path = self.image()
        quiet('mkntfs', '-F', '-q', '-f', path)
        entries = [(name, b'x') for name in files]
        if hibernation is not None:
            entries.append(('hiberfil.sys', hibernation))
        for name, data in entries:
            source = os.path.join(self.scratch.name, 'source')
            Path(source).write_bytes(data)
            quiet('ntfscp', '-q', path, source, name)
        return path

    def linux(self):
        path = self.image()
        quiet('mke2fs', '-q', '-F', '-t', 'ext4', path)
        return path

    def unchanged(self, path, look):
        before = digest(path)
        result = look(path)
        self.assertEqual(digest(path), before, 'the look changed the volume')
        return result

    # Windows

    def test_windows_that_shut_down_completely_is_safe(self):
        path = self.windows(['Windows', 'Users'], hibernation=bytes(8192))
        self.assertEqual(self.unchanged(path, engine.windows_volume),
                         {'windows': True, 'asleep': False, 'unclean': False})

    def test_windows_without_a_hibernation_file_is_awake(self):
        path = self.windows(['Windows'])
        self.assertFalse(self.unchanged(path, engine.windows_volume)['asleep'])

    def test_hibernation_and_fast_startup_count_as_asleep(self):
        for mark in (b'HIBR', b'hibr'):
            path = self.windows(['Windows'], hibernation=mark + bytes(8188))
            facts = self.unchanged(path, engine.windows_volume)
            self.assertTrue(facts['asleep'], mark)
            self.assertFalse(facts['unclean'])

    def test_a_hibernation_file_that_cannot_prove_windows_awake_counts_as_asleep(self):
        path = self.windows(['Windows'], hibernation=b'short')
        self.assertTrue(self.unchanged(path, engine.windows_volume)['asleep'])

    def test_a_hibernation_file_that_is_never_read_counts_as_asleep(self):
        stuck = os.path.join(self.scratch.name, 'stuck')
        os.mkdir(stuck)
        tool = Path(stuck, 'ntfscat')
        tool.write_text('#!/bin/sh\necho $$ > "$0.pid"\nexec sleep 60\n')
        tool.chmod(0o755)
        tools = dict(engine.TOOLS, PATH=stuck + ':' + engine.TOOLS['PATH'])
        with mock.patch.object(engine, 'TOOLS', tools), mock.patch.object(engine, 'LOOK_SECONDS', 0.5):
            self.assertTrue(engine.asleep(self.image()))
        # The look does not leave its tool behind.
        with self.assertRaises(ProcessLookupError):
            os.kill(int(Path(stuck, 'ntfscat.pid').read_text()), 0)

    def test_a_volume_without_windows_is_only_files(self):
        path = self.windows(['Photos'])
        self.assertFalse(self.unchanged(path, engine.windows_volume)['windows'])

    def test_a_volume_windows_wants_to_check_is_unclean(self):
        path = self.windows(['Windows'])
        quiet('ntfsfix', path)   # Schedules the check Windows runs after a crash.
        facts = self.unchanged(path, engine.windows_volume)
        self.assertTrue(facts['unclean'])
        self.assertFalse(facts['asleep'])

    def test_a_journal_windows_never_closed_is_unclean(self):
        # A Windows cut off while idle: nothing is marked for checking, so
        # ntfsresize has no objection. Only ntfs-3g's probe reads the journal.
        refusing = os.path.join(self.scratch.name, 'refusing')
        os.mkdir(refusing)
        tool = Path(refusing, 'ntfs-3g.probe')
        tool.write_text('#!/bin/sh\necho "$@" > "$0.asked"\nexit 14\n')
        tool.chmod(0o755)
        path = self.windows(['Windows'])
        tools = dict(engine.TOOLS, PATH=refusing + ':' + engine.TOOLS['PATH'])
        with mock.patch.object(engine, 'TOOLS', tools):
            facts = self.unchanged(path, engine.windows_volume)
        self.assertEqual(facts, {'windows': True, 'asleep': False, 'unclean': True})
        self.assertEqual(Path(refusing, 'ntfs-3g.probe.asked').read_text().split(), ['--readwrite', path])

    def test_a_journal_that_cannot_be_asked_about_is_unclean(self):
        without = os.path.join(self.scratch.name, 'without')
        os.mkdir(without)
        for tool in ('ntfsls', 'ntfscat', 'ntfsresize'):
            os.symlink(shutil.which(tool), os.path.join(without, tool))
        path = self.windows(['Windows'])
        with mock.patch.object(engine, 'TOOLS', dict(engine.TOOLS, PATH=without)):
            self.assertTrue(self.unchanged(path, engine.windows_volume)['unclean'])

    def test_something_that_is_not_a_windows_volume_is_unread(self):
        path = self.image(4)
        self.assertEqual(engine.windows_volume(path), {'unread': True})

    # Linux

    def test_a_cleanly_closed_linux_volume_is_safe(self):
        path = self.linux()
        self.assertEqual(self.unchanged(path, engine.linux_volume), {'unclean': False})

    def test_a_linux_volume_still_in_use_is_unclean(self):
        path = self.linux()
        quiet('debugfs', '-w', '-R', 'feature needs_recovery', path)
        self.assertEqual(self.unchanged(path, engine.linux_volume), {'unclean': True})

    def test_something_that_is_not_a_linux_volume_is_unread(self):
        self.assertEqual(engine.linux_volume(self.image(4)), {'unread': True})

    def test_swap_holding_a_hibernating_system_is_asleep(self):
        path = self.image(8)
        quiet('mkswap', path)
        self.assertEqual(self.unchanged(path, engine.swap_volume), {'asleep': False})
        with open(path, 'r+b') as file:
            file.seek(PAGE - 10)
            file.write(b'S1SUSPEND\0')
        self.assertEqual(self.unchanged(path, engine.swap_volume), {'asleep': True})

    # The last look before a resize

    def refusal(self, path, found):
        def fail(code, message):
            raise Refused(code)
        with mock.patch.object(engine, 'volumes', return_value=found), mock.patch.object(engine, 'fail', fail):
            try:
                engine.refuse_unsafe({'beside': {'volume': path, 'keep': 1}})
            except Refused as refused:
                return str(refused)
        return None

    def test_a_safe_windows_volume_may_be_resized(self):
        path = self.windows(['Windows'], hibernation=bytes(8192))
        other = self.windows(['Photos'])
        self.assertIsNone(self.refusal(path, {path: 'ntfs', other: 'ntfs', '/dev/fake1': 'vfat'}))

    def test_windows_that_went_to_sleep_since_the_check_is_refused(self):
        path = self.windows(['Windows'], hibernation=b'HIBR' + bytes(8188))
        self.assertEqual(self.refusal(path, {path: 'ntfs'}), 'asleep')

    def test_a_sleeping_windows_on_another_volume_is_refused(self):
        files = self.windows(['Photos'])
        system = self.windows(['Windows'], hibernation=b'HIBR' + bytes(8188))
        self.assertEqual(self.refusal(files, {files: 'ntfs', system: 'ntfs'}), 'asleep')

    def test_an_unclean_volume_is_refused(self):
        path = self.windows(['Windows'])
        quiet('ntfsfix', path)
        self.assertEqual(self.refusal(path, {path: 'ntfs'}), 'unclean')
        path = self.linux()
        quiet('debugfs', '-w', '-R', 'feature needs_recovery', path)
        self.assertEqual(self.refusal(path, {path: 'ext4'}), 'unclean')

    def test_a_hibernating_linux_is_refused(self):
        path = self.linux()
        self.assertIsNone(self.refusal(path, {path: 'ext4', '/dev/fake2': 'swap'}))
        self.assertEqual(self.refusal(path, {path: 'ext4', '/dev/fake2': 'swsuspend'}), 'asleep')

    def test_anything_else_is_refused(self):
        path = self.linux()
        self.assertEqual(self.refusal(path, {path: 'btrfs'}), 'cannot-share')
        self.assertEqual(self.refusal(path, {'/dev/fake1': 'ext4'}), 'cannot-share')
        self.assertEqual(self.refusal(path, None), 'cannot-share')
        self.assertEqual(self.refusal(None, {path: 'ext4'}), 'cannot-share')
        self.assertEqual(self.refusal(self.image(4), {}), 'cannot-share')

    # The computer's clock, where Windows stays

    def stays(self, request, listing):
        """windows_stays with the computer's volumes listed as given: a line
        of path, parent drive and kind for each."""
        real = engine.look

        def look(command, *rest):
            if command[0] != 'lsblk':
                return real(command, *rest)
            if listing is None:
                return None
            return subprocess.CompletedProcess(command, 0, ''.join(' '.join(line) + '\n' for line in listing), '')
        with mock.patch.object(engine, 'look', look):
            return engine.windows_stays(request)

    def test_windows_beside_lumenstep_keeps_the_clock_its_way(self):
        path = self.windows(['Windows', 'Users'])
        listing = [('/dev/sda', '', ''), (path, 'sda', 'ntfs'), ('/dev/sda1', 'sda', 'vfat')]
        request = {'mode': 'beside', 'drive': {'path': '/dev/sda'}, 'beside': {'volume': path}}
        self.assertTrue(self.stays(request, listing))

    def test_windows_on_the_drive_being_erased_does_not_stay(self):
        path = self.windows(['Windows'])
        listing = [('/dev/sda', '', ''), (path, 'sda', 'ntfs')]
        self.assertFalse(self.stays({'mode': 'erase', 'drive': {'path': '/dev/sda'}}, listing))

    def test_windows_on_another_drive_stays(self):
        path = self.windows(['Windows'])
        listing = [('/dev/sda', '', ''), ('/dev/sda1', 'sda', 'ext4'), ('/dev/sdb', '', ''), (path, 'sdb', 'ntfs')]
        self.assertTrue(self.stays({'mode': 'erase', 'drive': {'path': '/dev/sda'}}, listing))

    def test_a_volume_of_files_is_not_windows(self):
        path = self.windows(['Photos'])
        listing = [(path, 'sdb', 'ntfs'), (self.linux(), 'sdb', 'ext4')]
        self.assertFalse(self.stays({'mode': 'erase', 'drive': {'path': '/dev/sda'}}, listing))

    def test_what_cannot_be_listed_or_read_is_not_windows(self):
        request = {'mode': 'erase', 'drive': {'path': '/dev/sda'}}
        self.assertFalse(self.stays(request, None))
        self.assertFalse(self.stays(request, [(self.image(4), 'sdb', 'ntfs')]))
        self.assertFalse(self.stays({'mode': 'erase'}, []))

    def test_the_closer_look_goes_by_what_the_volume_is(self):
        path = self.windows(['Windows'])
        self.assertTrue(engine.closer({'kind': 'ntfs', 'path': path})['windows'])
        self.assertEqual(engine.closer({'kind': 'ext4', 'path': self.linux()}), {'unclean': False})
        self.assertEqual(engine.closer({'kind': 'btrfs', 'path': path}), {})
        report = {'drives': [{'volumes': [{'kind': 'ntfs', 'path': path, 'used': 5}]}]}
        engine.look_closer(report)
        self.assertEqual(report['drives'][0]['volumes'][0],
                         {'kind': 'ntfs', 'path': path, 'used': 5, 'windows': True, 'asleep': False, 'unclean': False})


class SomeoneElse(unittest.TestCase):
    """A computer set up for someone else: no account, and first start."""
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)

    def image(self, helper=True, folder=True):
        """A stand-in for the system the installer copies to the drive."""
        root = tempfile.mkdtemp(dir=self.scratch.name)
        if helper:
            os.makedirs(os.path.dirname(root + engine.FIRST_START))
            Path(root + engine.FIRST_START).write_text('#!/bin/sh\n')
            os.chmod(root + engine.FIRST_START, 0o755)
        if folder:
            os.makedirs(root + '/var/lib/lumenstep-first-start')
        return root

    def answer(self, request, image=None):
        def fail(code, message):
            raise Refused(code)
        offered = engine.first_start(image) if image else False
        with mock.patch.object(engine, 'fail', fail), mock.patch.object(engine, 'first_start', return_value=offered):
            try:
                return engine.account_for(request)
            except Refused as refused:
                return str(refused)

    def test_it_is_offered_only_when_the_copied_system_can_ask(self):
        self.assertTrue(engine.first_start(self.image()))
        self.assertFalse(engine.first_start(self.image(helper=False)))
        self.assertFalse(engine.first_start(self.image(folder=False)))
        # A helper that cannot be run is not one.
        image = self.image()
        os.chmod(image + engine.FIRST_START, 0o644)
        self.assertFalse(engine.first_start(image))
        self.assertFalse(engine.first_start(self.scratch.name + '/nothing'))

    def test_an_ordinary_request_makes_the_account_now(self):
        request = {'user': {'name': 'Maya Lin', 'login': 'maya', 'computer': 'maya-laptop', 'password': 'p'}}
        self.assertEqual(self.answer(dict(request)), ('now', ''))
        self.assertEqual(self.answer(dict(request, account='now')), ('now', ''))

    def test_a_request_for_someone_else_keeps_only_the_computers_name(self):
        request = {'account': 'first-start',
                   'user': {'computer': 'lumenstep-laptop', 'name': 'Maya Lin', 'login': 'maya', 'password': 'secret'}}
        self.assertEqual(self.answer(request, self.image()), ('first-start', 'lumenstep-laptop'))
        self.assertEqual(request['user'], {'computer': 'lumenstep-laptop'})

    def test_a_usb_drive_from_before_first_start_refuses(self):
        request = {'account': 'first-start', 'user': {'computer': 'lumenstep-laptop'}}
        self.assertEqual(self.answer(request, self.image(helper=False)), 'no-first-start')
        self.assertEqual(self.answer(dict(request)), 'no-first-start')

    def test_a_name_no_computer_could_have_refuses(self):
        for computer in ('', 'Lumen Step', '-laptop', 'laptop-', 'a' * 64, 'x\ny', 'lumenstep_laptop', None, 7):
            request = {'account': 'first-start', 'user': {'computer': computer}}
            self.assertEqual(self.answer(request, self.image()), 'bad-request', computer)
        self.assertEqual(self.answer({'account': 'first-start'}, self.image()), 'bad-request')
        self.assertEqual(self.answer({'account': 'first-start', 'user': 'maya'}, self.image()), 'bad-request')
        self.assertEqual(self.answer({'account': 'later', 'user': {'computer': 'a'}}, self.image()), 'bad-request')

    def test_the_settings_leave_out_the_account_and_the_networks(self):
        usual = (HERE / 'calamares/settings.conf').read_text()
        made = engine.without_account(usual)
        steps = lambda text: [line.strip() for line in text.splitlines() if line.strip().startswith('- ')]
        self.assertEqual([step for step in steps(usual) if step not in ('- users', '- networkcfg')], steps(made))
        self.assertNotIn('users', made)
        self.assertNotIn('networkcfg', made)
        # Everything else is the usual file, line for line.
        self.assertEqual([line for line in usual.splitlines() if line.strip() not in ('- users', '- networkcfg')],
                         made.splitlines())
        # The keyboard is still set, and the finishing script still runs.
        self.assertEqual(steps(made).count('- keyboard'), 2)
        self.assertIn('- shellprocess@finish', steps(made))

    def test_settings_that_changed_shape_are_not_guessed_at(self):
        usual = (HERE / 'calamares/settings.conf').read_text()
        self.assertIsNone(engine.without_account(usual.replace('  - networkcfg\n', '')))
        self.assertIsNone(engine.without_account(usual.replace('  - users\n', '', 1)))
        self.assertIsNone(engine.without_account(''))

    def test_the_settings_folder_is_made_for_this_installation(self):
        # As packaged, the folder also holds a link to Calamares' own qml,
        # and Calamares refuses to start from a folder without one.
        home, state = self.scratch.name + '/home', self.scratch.name + '/state'
        shutil.copytree(HERE / 'calamares', home)
        os.symlink('/usr/share', home + '/qml')
        os.mkdir(state)
        self.assertEqual(engine.settings_for('now', home, state), home)
        self.assertEqual(os.listdir(state), [])
        for _ in range(2):   # A second installation after a failed one starts the folder over.
            own = engine.settings_for('first-start', home, state)
            self.assertEqual(own, state + '/calamares')
            self.assertEqual(sorted(os.listdir(own)), ['branding', 'modules', 'qml', 'settings.conf'])
            self.assertEqual(Path(own, 'settings.conf').read_text(),
                             engine.without_account(Path(home, 'settings.conf').read_text()))
            for shared in ('branding', 'modules', 'qml'):
                self.assertEqual(os.readlink(f'{own}/{shared}'), f'{home}/{shared}')
            self.assertTrue(os.path.samefile(own + '/modules/users.conf', home + '/modules/users.conf'))
            self.assertTrue(os.path.isdir(own + '/branding/lumenstep'))
        broken = tempfile.mkdtemp(dir=self.scratch.name)
        Path(broken, 'settings.conf').write_text('sequence:\n- exec:\n  - partition\n')
        self.assertIsNone(engine.settings_for('first-start', broken, state))


class BackupDrivesProbe(unittest.TestCase):
    def setUp(self):
        self.scratch = tempfile.TemporaryDirectory()
        self.addCleanup(self.scratch.cleanup)

    def make_backup_dir(self, name, payload=None):
        root = Path(self.scratch.name, name)
        meta_dir = root / '.lumenstep-backup'
        meta_dir.mkdir(parents=True)
        if payload is not None:
            (meta_dir / 'drive.json').write_text(payload if isinstance(payload, str) else __import__('json').dumps(payload))
        return root

    def test_detects_partitioned_and_whole_disk_backup_drives(self):
        import json
        vol = self.make_backup_dir('vol', {
            'uuid': 'backup-uuid-1',
            'name': 'Desk Backup',
            'encrypted': True,
            'last_backup': '2026-12-28T18:00:00-06:00',
            'accounts': ['maya'],
        })
        whole = self.make_backup_dir('whole', {
            'uuid': 'backup-uuid-2',
            'name': 'Travel Drive',
            'encrypted': False,
            'last_backup': '2026-12-27T09:15:00-06:00',
            'accounts': ['maya', 'sam'],
        })
        plain = Path(self.scratch.name, 'plain')
        plain.mkdir()
        report = {
            'drives': [
                {'path': '/dev/sdb', 'volumes': [{'path': str(vol), 'kind': 'btrfs'}, {'path': str(plain), 'kind': 'ext4'}]},
                {'path': str(whole), 'volumes': []},
            ],
        }
        engine.look_closer(report)
        self.assertEqual(report['backup_drives'], [
            {
                'path': str(vol), 'drive': '/dev/sdb', 'uuid': 'backup-uuid-1', 'name': 'Desk Backup',
                'encrypted': True, 'locked': False, 'last_backup': '2026-12-28T18:00:00-06:00', 'accounts': ['maya'],
            },
            {
                'path': str(whole), 'drive': str(whole), 'uuid': 'backup-uuid-2', 'name': 'Travel Drive',
                'encrypted': False, 'locked': False, 'last_backup': '2026-12-27T09:15:00-06:00', 'accounts': ['maya', 'sam'],
            },
        ])

    def test_ignores_missing_malformed_and_symlinked_metadata(self):
        bad_json = self.make_backup_dir('bad', '{not valid')
        missing_fields = self.make_backup_dir('missing', '{"name":"No UUID"}')
        target = Path(self.scratch.name, 'real-backup')
        target.mkdir()
        (target / 'drive.json').write_text('{"uuid":"u","name":"Linked","encrypted":false,"last_backup":""}')
        sym_dir = Path(self.scratch.name, 'sym-dir')
        sym_dir.mkdir()
        os.symlink(target, sym_dir / '.lumenstep-backup')
        sym_file = self.make_backup_dir('sym-file')
        os.symlink(target / 'drive.json', sym_file / '.lumenstep-backup' / 'drive.json')

        for path in (bad_json, missing_fields, sym_dir, sym_file):
            self.assertIsNone(engine.backup_volume(str(path)), str(path))

    def test_detects_locked_luks2_backup_drive_read_only(self):
        luks_dump = (
            'LUKS header information\n'
            'Version:       \t2\n'
            'Label:         \tHome Backup\n'
            'Subsystem:     \tlumenstep-backup\n'
            'UUID:          \t11111111-2222-3333-4444-555555555555\n'
        )

        def fake_look(command, *rest):
            if command[0] == 'findmnt':
                return subprocess.CompletedProcess(command, 1, '', '')
            if command[:2] == ['cryptsetup', 'luksDump']:
                return subprocess.CompletedProcess(command, 0, luks_dump, '')
            return None

        with mock.patch.object(engine, 'look', fake_look):
            meta = engine.backup_volume('/dev/sdb1', kind='luks2', locked=True)
        self.assertEqual(meta, {
            'uuid': '11111111-2222-3333-4444-555555555555',
            'name': 'Home Backup',
            'encrypted': True,
            'locked': True,
            'last_backup': '',
            'accounts': [],
        })

    def test_root_mount_uses_read_only_norecovery_options(self):
        calls = []

        def fake_look(command, *rest):
            calls.append(command)
            if command[0] == 'findmnt':
                return subprocess.CompletedProcess(command, 1, '', '')
            if command[0] in ('mount', 'umount'):
                return subprocess.CompletedProcess(command, 0, '', '')
            return None

        with mock.patch.object(engine, 'look', fake_look), \
                mock.patch.object(engine, 'STATE', self.scratch.name), \
                mock.patch.object(os, 'geteuid', lambda: 0), \
                mock.patch.object(engine, '_read_drive_json', return_value=None):
            self.assertIsNone(engine.backup_volume('/dev/sdc1', kind='btrfs'))
        mount_cmd = next(cmd for cmd in calls if cmd[0] == 'mount')
        self.assertEqual(mount_cmd[:5], ['mount', '-t', 'btrfs', '-o', 'ro,norecovery,nosuid,nodev,noexec'])
        self.assertTrue(any(cmd[0] == 'umount' for cmd in calls))


if __name__ == '__main__':
    unittest.main()
