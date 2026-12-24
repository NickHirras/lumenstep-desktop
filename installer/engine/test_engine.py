# SPDX-License-Identifier: GPL-2.0-or-later
"""Checks the engine's closer look at other systems, against scratch image
files. No drive is read, and every look must leave its image as it found it.

    python3 -B -m unittest installer/engine/test_engine.py

Needs ntfs-3g and e2fsprogs on this machine; without them the checks are
skipped. The ISO build runs them inside the live system, where they must run.
"""
import hashlib
import importlib.machinery
import importlib.util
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


if __name__ == '__main__':
    unittest.main()
