# SPDX-License-Identifier: GPL-2.0-or-later
"""Checks restore/restore against stand-ins for snapper, Btrfs Assistant and the
drive. Nothing is listed, restored or deleted for real.

    python3 -B -m unittest restore/test_restore.py
"""
import importlib.machinery
import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

HERE = Path(__file__).resolve().parent
loader = importlib.machinery.SourceFileLoader('lumenstep_restore', str(HERE / 'restore'))
spec = importlib.util.spec_from_loader(loader.name, loader)
restore = importlib.util.module_from_spec(spec)
loader.exec_module(restore)

DRIVE = '3a5f0d52-1111-4222-8333-444455556666'
SNAPPER = {'root': [
    {'number': 0, 'type': 'single', 'date': '', 'description': 'current'},
    {'number': 1, 'type': 'single', 'date': '2026-12-22 09:00:00', 'description': 'timeline'},
    {'number': 2, 'type': 'pre', 'date': '2026-12-23 13:31:25', 'description': 'apt'},
    {'number': 3, 'type': 'post', 'date': '2026-12-23 13:33:02', 'description': 'apt'},
    {'number': 4, 'type': 'single', 'date': '2026-12-23 08:01:00', 'description': 'boot'},
    {'number': 5, 'type': 'single', 'date': '2026-12-21 18:20:00', 'description': 'Before the new printer'},
]}
# What grub-btrfs writes: a menu per copy, holding an entry per kernel.
GRUB = '''menuentry '>> Restore LumenStep <<' { true; }
submenu '| 2026-12-23 13:33:02 | post apt |' {
    submenu '| 2026-12-23 13:33:02 | post apt |' { echo }
    menuentry '  vmlinuz-6.12.57+deb13-amd64 & initrd.img-6.12.57+deb13-amd64' ${CLASS} "snapshots-btrfs-id" {
        echo 'Loading Snapshot: 2026-12-23 13:33:02 @snapshots/3/snapshot'
        search --no-floppy --fs-uuid --set=root DRIVE
        linux "/@snapshots/3/snapshot/boot/vmlinuz-6.12.57+deb13-amd64" root=UUID=DRIVE rootflags=defaults,noatime,subvol="@snapshots/3/snapshot" quiet noresume
        initrd "/@snapshots/3/snapshot/boot/initrd.img-6.12.57+deb13-amd64"
    }
    menuentry '  vmlinuz-6.12.63+deb13-amd64 & initrd.img-6.12.63+deb13-amd64' ${CLASS} "snapshots-btrfs-id" {
        echo 'Loading Snapshot: 2026-12-23 13:33:02 @snapshots/3/snapshot'
        search --no-floppy --fs-uuid --set=root DRIVE
        linux "/@snapshots/3/snapshot/boot/vmlinuz-6.12.63+deb13-amd64" root=UUID=DRIVE rootflags=defaults,noatime,subvol="@snapshots/3/snapshot" quiet noresume
        initrd "/@snapshots/3/snapshot/boot/initrd.img-6.12.63+deb13-amd64"
    }
}
submenu '| 2026-12-23 13:31:25 | pre apt |' {
    menuentry '  vmlinuz-6.12.57+deb13-amd64 & initrd.img-6.12.57+deb13-amd64' ${CLASS} "snapshots-btrfs-id" {
        linux "/@snapshots/2/snapshot/boot/vmlinuz-6.12.57+deb13-amd64" root=UUID=DRIVE rootflags=defaults,noatime,subvol="@snapshots/2/snapshot" quiet noresume
        initrd "/@snapshots/2/snapshot/boot/initrd.img-6.12.57+deb13-amd64"
    }
}
submenu '| 2026-12-01 10:00:00 | gone |' {
    menuentry '  vmlinuz-6.12.57+deb13-amd64 & initrd.img-6.12.57+deb13-amd64' ${CLASS} "snapshots-btrfs-id" {
        linux "/@snapshots/99/snapshot/boot/vmlinuz-6.12.57+deb13-amd64" root=UUID=DRIVE rootflags=subvol="@snapshots/99/snapshot"
    }
}
'''


def result(stdout='', code=0, stderr=''):
    return SimpleNamespace(stdout=stdout, stderr=stderr, returncode=code)


class Machine:
    """A stand-in computer: what is mounted, what the drive holds, and how the
    tools answer. It records every command it is given."""
    def __init__(self, root='/@rootfs', restore_fails=False, mapped='@rootfs'):
        self.root, self.restore_fails, self.mapped = root, restore_fails, mapped
        self.commands = []
        self.kept = None            # Where the copies are kept, once a test makes some.
        self.deletes = lambda command: True   # Whether snapper removes what it is asked to.
        self.parts = {
            '@rootfs': ('uuid-system', '-'), '@home': ('uuid-home', '-'), '@snapshots': ('uuid-copies', '-'),
            **{f'@snapshots/{n}/snapshot': (f'uuid-copy-{n}', 'uuid-system') for n in range(1, 6)},
        }

    def mounted(self, path):
        return {'/': ('btrfs', self.root, DRIVE), '/.snapshots': ('btrfs', '/@snapshots', DRIVE)}.get(path, ('', '', ''))

    def run(self, command, check=True, env=None):
        self.commands.append(command)
        name = command[0]
        if name == 'snapper' and 'list' in command:
            return result(json.dumps(SNAPPER))
        if name == 'snapper' and 'delete' in command:
            if not self.deletes(command):
                return result('', 1, 'no')
            for number in command[command.index('delete') + 1:]:
                shutil.rmtree(f'{self.kept}/{number}')
        if name == 'btrfs' and command[1:3] == ['subvolume', 'list']:
            return result(''.join(f'ID 1 gen 1 top level 5 parent_uuid {parent} uuid {own} path {path}\n'
                                  for path, (own, parent) in self.parts.items()))
        if name == 'btrfs-assistant-bin' and command[1] == '--list':
            return result(''.join(f'{index}\t{self.mapped}\t{number}\t2026-12-23\tsingle\t@snapshots/{number}/snapshot\t{DRIVE}\n'
                                  for index, number in enumerate(range(1, 6), 1)))
        if name == 'btrfs-assistant-bin' and command[1] == '--restore':
            if self.restore_fails:
                return result('', 1, 'boom')
            number = int(command[2])
            self.parts['@rootfs_backup_2026-12-23T19:00:00.000Z'] = self.parts['@rootfs']
            self.parts['@rootfs'] = ('uuid-new-system', f'uuid-copy-{number}')
            return result('Snapshot restoration complete.')
        if name == 'btrfs' and command[1:3] == ['subvolume', 'delete']:
            path = command[-1].split('/drive/', 1)[1]
            if path not in self.parts:
                return result('', 1, 'not found')
            del self.parts[path]
        return result()


class Clock:
    """Time that passes only when the helper waits."""
    def __init__(self):
        self.now, self.waits = 0.0, []

    def monotonic(self):
        return self.now

    def sleep(self, seconds):
        self.waits.append(seconds)
        self.now += seconds


class RestoreTest(unittest.TestCase):
    def setUp(self):
        self.clock = Clock()
        self.patch(time=self.clock)
        self.state = tempfile.mkdtemp()
        config = Path(self.state, 'root-config')
        config.write_text('SUBVOLUME="/"\n')
        self.machine = Machine()
        self.patch(CONFIG=str(config), STATE=self.state + '/run', LOG=self.state + '/log')
        self.use(self.machine)

    def patch(self, **values):
        for name, value in values.items():
            patcher = mock.patch.object(restore, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def use(self, machine):
        self.machine = machine
        self.patch(run=machine.run, mounted=machine.mounted)
        geteuid = mock.patch.object(os, 'geteuid', lambda: 0)
        geteuid.start()
        self.addCleanup(geteuid.stop)

    def ran(self, *start):
        return [command for command in self.machine.commands if command[:len(start)] == list(start)]

    def call(self, *arguments):
        """Run the helper as the command line would, and return (status, reports)."""
        out = io.StringIO()
        with mock.patch('sys.argv', ['restore', *arguments]), redirect_stdout(out):
            status = restore.main()
        reports = [json.loads(line) for line in out.getvalue().splitlines()]
        # A restore first says that it has begun. Tests look at what it said after.
        self.began = [report for report in reports if report['event'] == 'started']
        return status, [report for report in reports if report['event'] != 'started']

    def test_lists_copies_newest_first_in_plain_words(self):
        status, (report,) = self.call('list')
        self.assertEqual(status, 0)
        self.assertIsNone(report['started'])
        self.assertEqual([(copy['number'], copy['kind'], copy['label']) for copy in report['copies']], [
            (3, 'after-update', 'After an update'), (2, 'before-update', 'Before an update'),
            (4, 'startup', 'When the computer started'), (1, 'automatic', 'Saved automatically'),
            (5, 'named', 'Before the new printer')])
        self.assertEqual(report['copies'][0]['date'], '2026-12-23T13:33:02')

    def test_words_the_copies_from_installing_and_from_first_start(self):
        # What an installation saves, and what first start saves on a computer set up for someone
        # else, where it takes the first one's place.
        made = [{'number': 1, 'type': 'single', 'date': '2026-12-20 10:00:00', 'description': 'installed'},
                {'number': 2, 'type': 'single', 'date': '2026-12-24 17:30:00', 'description': 'set up'}]
        with mock.patch.dict(SNAPPER, root=made):
            status, (report,) = self.call('list')
        self.assertEqual(status, 0)
        self.assertEqual([(copy['number'], copy['kind'], copy['label']) for copy in report['copies']], [
            (2, 'installed', 'When this computer was set up'), (1, 'installed', 'When LumenStep was installed')])
        # Each was made for a reason, so the startup menu offers it.
        self.assertEqual([copy['number'] for copy in restore.offered(report['copies'])], [2, 1])

    def test_knows_the_copy_it_started_from(self):
        self.use(Machine(root='/@snapshots/4/snapshot'))
        self.assertEqual(self.call('list')[1][0]['started'], 4)

    def test_refuses_other_arrangements(self):
        for root in ('/', '/@', '/@rootfs_backup_2026', '/@snapshots/x/snapshot', '/@home'):
            self.use(Machine(root=root))
            status, (report,) = self.call('list')
            self.assertEqual((status, report['event'], report['code']), (1, 'unavailable', 'unsupported'), root)
            status, (report,) = self.call('apply', '3')
            self.assertEqual((report['code'], report['changed']), ('unsupported', False), root)
            self.assertFalse(self.ran('btrfs-assistant-bin'), root)
            self.assertEqual(self.call('ready')[0], 1)

    def test_says_when_copies_are_off(self):
        os.unlink(restore.CONFIG)
        self.assertEqual(self.call('list')[1][0]['code'], 'off')
        self.assertEqual(self.call('ready')[0], 1)

    def test_restores_the_chosen_copy_and_keeps_a_way_back(self):
        status, reports = self.call('apply', '2')
        self.assertEqual((status, reports), (0, [{'event': 'done', 'number': 2}]))
        self.assertEqual(self.began, [{'event': 'started', 'number': 2}])
        # How things are now is saved first, then exactly the chosen copy is put back.
        created, = self.ran('snapper', '--no-dbus', '-c', 'root', 'create')
        self.assertIn('Before restoring', created)
        self.assertEqual(self.ran('btrfs-assistant-bin', '--restore'), [['btrfs-assistant-bin', '--restore', '2']])
        self.assertLess(self.machine.commands.index(created),
                        self.machine.commands.index(['btrfs-assistant-bin', '--restore', '2']))
        self.assertIn('copy 2 is in place', Path(restore.LOG).read_text())

    def test_started_from_a_copy_it_cannot_save_first(self):
        self.use(Machine(root='/@snapshots/2/snapshot'))
        status, reports = self.call('apply', '2')
        self.assertEqual((status, reports[-1]['event']), (0, 'done'))
        self.assertFalse(self.ran('snapper', '--no-dbus', '-c', 'root', 'create'))

    def test_a_copy_that_is_gone_changes_nothing(self):
        for number in ('9', '0', 'x', '-1', ''):
            status, (report,) = self.call('apply', number)
            self.assertEqual((status, report['code'], report['changed']), (1, 'missing', False), number)
        self.assertFalse(self.ran('btrfs-assistant-bin', '--restore'))

    def test_will_not_restore_onto_anything_but_the_system(self):
        self.use(Machine(mapped='@home'))
        status, (report,) = self.call('apply', '2')
        self.assertEqual((report['code'], report['changed']), ('unsupported', False))
        self.assertFalse(self.ran('btrfs-assistant-bin', '--restore'))

    def test_a_failed_restore_says_whether_the_system_changed(self):
        self.use(Machine(restore_fails=True))
        status, (report,) = self.call('apply', '2')
        self.assertEqual((status, report['event'], report['code'], report['changed']), (1, 'failed', 'failed', False))

        # The tool reports success but the system is not a copy of what was chosen.
        machine = Machine()
        real = machine.run

        def wrong(command, check=True, env=None):
            if command[:2] == ['btrfs-assistant-bin', '--restore']:
                machine.parts['@rootfs'] = ('uuid-other', 'uuid-copy-5')
                return result('done')
            return real(command, check, env)
        machine.run = wrong
        self.use(machine)
        status, (report,) = self.call('apply', '2')
        self.assertEqual((report['code'], report['changed']), ('failed', True))

    def test_a_restore_that_changed_nothing_is_asked_for_again(self):
        machine = Machine()
        real, asked = machine.run, []

        def busy_once(command, check=True, env=None):
            if command[:2] == ['btrfs-assistant-bin', '--restore']:
                asked.append(command)
                if len(asked) == 1:
                    return result('', 1, 'Error: Failed to make a backup of target subvolume')
            return real(command, check, env)
        machine.run = busy_once
        self.use(machine)
        status, (report,) = self.call('apply', '2')
        self.assertEqual((status, report['event'], len(asked)), (0, 'done', 2))

        # It gives up after a few tries, having changed nothing.
        self.use(Machine(restore_fails=True))
        status, (report,) = self.call('apply', '2')
        self.assertEqual((report['code'], report['changed']), ('failed', False))
        self.assertEqual(len(self.ran('btrfs-assistant-bin', '--restore')), restore.ATTEMPTS)

    def test_waits_while_another_tool_holds_the_drive_read_only(self):
        machine = Machine()
        real, looks = machine.run, []

        def listing_copies(command, check=True, env=None):
            if command[0] == 'findmnt':
                looks.append(command)
                held = f'{DRIVE} / ro,relatime,subvolid=5\n' if len(looks) < 3 else ''
                return result(f'{DRIVE} /@rootfs rw,noatime,subvolid=256\n{held}')
            if command[:2] == ['btrfs-assistant-bin', '--restore']:
                self.assertEqual(len(looks), 3, 'asked while the drive was held read-only')
            return real(command, check, env)
        machine.run = listing_copies
        self.use(machine)
        status, (report,) = self.call('apply', '2')
        self.assertEqual((status, report['event']), (0, 'done'))

    def console(self, *typed):
        """Run the plain-text screen with these lines typed, and return (status, what it showed)."""
        answers = iter(typed)
        out = io.StringIO()
        with mock.patch('sys.argv', ['restore', 'console']), redirect_stdout(out), \
                mock.patch('builtins.input', lambda: next(answers)):
            status = restore.main()
        return status, out.getvalue()

    def test_asks_in_plain_text_when_the_screen_cannot_be_shown(self):
        self.use(Machine(root='/@snapshots/3/snapshot'))
        status, shown = self.console('what', '', 'R', '')
        self.assertEqual(status, 0)
        self.assertIn('Wed Dec 23, 1:33 PM - After an update', shown)
        self.assertEqual(shown.count('  > '), 3, 'it asks until the answer is one it offered')
        self.assertIn('LumenStep is restored.', shown)
        self.assertEqual(self.machine.parts['@rootfs'][1], 'uuid-copy-3')
        self.assertEqual(self.ran('systemctl', 'reboot'), [['systemctl', 'reboot', '--no-wall']])

        self.use(Machine(root='/@snapshots/3/snapshot'))
        status, shown = self.console('s', '')
        self.assertFalse(self.ran('btrfs-assistant-bin'))
        self.assertEqual(self.ran('systemctl', 'reboot'), [['systemctl', 'reboot', '--no-wall']])
        self.assertNotIn('restored', shown)

        self.use(Machine(root='/@snapshots/3/snapshot', restore_fails=True))
        status, shown = self.console('r', '')
        self.assertIn('Nothing was changed.', shown)
        self.assertIn('pick another copy', shown)
        self.assertEqual(self.ran('systemctl', 'reboot'), [['systemctl', 'reboot', '--no-wall']])

        # It is only for a computer that was started from a copy.
        self.use(Machine())
        self.assertEqual(self.console(), (1, ''))
        self.assertFalse(self.ran('systemctl'))

    def test_only_one_restore_at_a_time(self):
        held = restore.only_one()
        status, (report,) = self.call('apply', '2')
        self.assertEqual((report['code'], report['changed'], self.began), ('busy', False, []))
        self.assertGreaterEqual(self.clock.now, 30, 'it did not wait for the other to finish')
        self.assertFalse(self.ran('btrfs-assistant-bin'))
        # The startup entries are left for later instead of being written under a restore.
        self.assertEqual(self.call('menu'), (0, []))
        self.assertEqual(self.call('tidy'), (0, []))
        self.assertFalse(self.ran('update-grub') + self.ran(restore.GENERATOR) + self.ran('mount'))
        os.close(held)

    def test_needs_an_administrator(self):
        with mock.patch.object(os, 'geteuid', lambda: 1000):
            status, (report,) = self.call('apply', '2')
        self.assertEqual((status, report['code']), (1, 'denied'))
        self.assertFalse(self.ran('btrfs-assistant-bin'))

    def test_tidy_keeps_only_the_newest_set_aside_system(self):
        for stamp in ('2026-12-20T10:00:00.000Z', '2026-12-23T19:00:00.000Z', '2026-12-21T08:30:00.000Z'):
            self.machine.parts[f'@rootfs_backup_{stamp}'] = (f'uuid-{stamp}', '-')
        self.machine.parts['@rootfs_backup_notes'] = ('uuid-mine', '-')   # Someone's own. Not ours to remove.
        self.assertEqual(self.call('tidy')[0], 0)
        left = sorted(path for path in self.machine.parts if 'backup' in path)
        self.assertEqual(left, ['@rootfs_backup_2026-12-23T19:00:00.000Z', '@rootfs_backup_notes'])
        self.assertIn('@rootfs', self.machine.parts)
        self.assertEqual(len([p for p in self.machine.parts if p.startswith('@snapshots/')]), 5)
        self.assertEqual(self.ran('umount'), [['umount', restore.STATE + '/drive']])

    def keep(self, **copies):
        """Copies on the drive, each with the lines of its accounts (None for
        no table at all) and whether it holds first start's marker."""
        self.machine.kept = self.state + '/kept'
        self.patch(KEPT=self.machine.kept)
        system = 'root:x:0:0:root:/root:/bin/bash\n_greetd:x:100:100::/nonexistent:/usr/sbin/nologin\n' \
                 'nobody:x:65534:65534:nobody:/nonexistent:/usr/sbin/nologin\n'
        for name, (people, marker) in copies.items():
            root = Path(self.machine.kept, name.lstrip('n'), 'snapshot')
            (root / 'etc').mkdir(parents=True)
            if people is not None:
                (root / 'etc/passwd').write_text(system + ''.join(
                    f'{login}:x:{number}:{number}:,,,:/home/{login}:/bin/bash\n' for login, number in people))
            if marker:
                (root / 'var/lib/first').mkdir(parents=True)
                (root / 'var/lib/first/pending').write_text('first 1\n')
        return sorted(int(name) for name in os.listdir(self.machine.kept))

    def kept(self):
        return sorted(int(name) for name in os.listdir(self.machine.kept) if name.isdigit())

    def test_forgets_the_copies_from_before_the_computer_had_an_owner(self):
        maya = [('maya', 1000)]
        self.keep(n1=([], True),       # As installed for someone else: the marker and nobody.
                  n2=([], False),      # Saved before the marker was written. Nobody could sign in to it.
                  n3=(maya, True),     # Saved during Finish: the account, and still the marker.
                  n4=(maya, False),    # The owner's.
                  n5=(None, False),    # Not a system anyone could read. Left, and said.
                  n7=([('guest', 65533)], False))
        Path(self.machine.kept, '6').mkdir()            # A copy that is only half there.
        Path(self.machine.kept, 'notes').mkdir()        # Not a copy.
        with mock.patch.object(restore, 'menu') as menu:
            status, (report,) = self.call('forget-unowned', 'var/lib/first/pending')
        self.assertEqual((status, report), (0, {'event': 'forgotten', 'numbers': [1, 2, 3], 'left': []}))
        self.assertEqual(self.kept(), [4, 5, 6, 7])
        # Through snapper's own service, in one go, and the startup menu follows.
        self.assertEqual(self.ran('snapper'), [['snapper', '-c', 'root', 'delete', '1', '2', '3']])
        menu.assert_called_once_with()
        log = Path(self.state, 'log').read_text()
        self.assertIn('removed the copies from before this computer had an owner: 1, 2, 3', log)
        self.assertIn('copy 5 was left', log)
        # Asked again, there is nothing left to do and nothing is touched.
        with mock.patch.object(restore, 'menu') as menu:
            self.assertEqual(self.call('forget-unowned', 'var/lib/first/pending'),
                             (0, [{'event': 'forgotten', 'numbers': [], 'left': []}]))
        self.assertEqual(len(self.ran('snapper')), 1)
        menu.assert_not_called()

    def test_forgets_without_snappers_service_and_says_what_is_left(self):
        self.keep(n1=([], True), n2=([], True), n3=([('maya', 1000)], False))
        self.machine.deletes = lambda command: '--no-dbus' in command
        with mock.patch.object(restore, 'menu'):
            status, (report,) = self.call('forget-unowned', 'var/lib/first/pending')
        self.assertEqual((status, report['numbers'], self.kept()), (0, [1, 2], [3]))
        self.assertEqual([command[1] for command in self.ran('snapper')], ['-c', '--no-dbus'])

        self.keep(n8=([], False), n9=([], True))
        self.machine.deletes = lambda command: False
        with mock.patch.object(restore, 'menu') as menu:
            status, (report,) = self.call('forget-unowned', 'var/lib/first/pending')
        # Failing is what has the caller ask again. The menu is still brought up to date.
        self.assertEqual((status, report), (1, {'event': 'forgotten', 'numbers': [], 'left': [8, 9]}))
        self.assertEqual(self.kept(), [3, 8, 9])
        menu.assert_called_once_with()
        self.assertIn('could not remove the copies from before this computer had an owner: 8, 9',
                      Path(self.state, 'log').read_text())

    def test_forgetting_follows_nothing_out_of_a_copy(self):
        self.keep(n1=([('maya', 1000)], False), n2=([('maya', 1000)], False))
        outside = Path(self.state, 'outside/lib/first')
        outside.mkdir(parents=True)
        (outside / 'pending').write_text('first 1\n')
        # A link on the way to the marker, and an account table that is a link to an empty one.
        os.symlink(self.state + '/outside', f'{self.machine.kept}/1/snapshot/var')
        os.remove(f'{self.machine.kept}/2/snapshot/etc/passwd')
        os.symlink('/dev/null', f'{self.machine.kept}/2/snapshot/etc/passwd')
        with mock.patch.object(restore, 'menu') as menu:
            status, (report,) = self.call('forget-unowned', 'var/lib/first/pending')
        self.assertEqual((status, report['numbers'], self.kept()), (0, [], [1, 2]))
        self.assertFalse(self.ran('snapper'))
        menu.assert_not_called()

    def test_forgetting_needs_root_a_normal_start_and_a_place_inside_a_copy(self):
        self.keep(n1=([], True))
        for path in ('/var/lib/first/pending', '../1/snapshot/etc', 'var//lib', 'var/./lib', ''):
            with self.assertRaises(SystemExit):
                self.call('forget-unowned', path)
        with mock.patch.object(os, 'geteuid', lambda: 1000):
            status, (report,) = self.call('forget-unowned', 'var/lib/first/pending')
        self.assertEqual((status, report['code']), (1, 'denied'))
        self.use(Machine(root='/@snapshots/4/snapshot'))
        self.machine.kept = self.state + '/kept'
        status, (report,) = self.call('forget-unowned', 'var/lib/first/pending')
        self.assertEqual((status, report['code']), (1, 'unsupported'))
        held = restore.only_one()
        self.use(Machine())
        self.machine.kept = self.state + '/kept'
        status, (report,) = self.call('forget-unowned', 'var/lib/first/pending')
        self.assertEqual((status, report['code']), (1, 'busy'))
        os.close(held)
        self.assertEqual(self.kept(), [1])
        self.assertFalse(self.ran('snapper'))

    def test_tidy_leaves_a_single_set_aside_system(self):
        self.machine.parts['@rootfs_backup_2026-12-23T19:00:00.000Z'] = ('uuid-a', '-')
        self.assertEqual(self.call('tidy')[0], 0)
        self.assertFalse(self.ran('mount'))

    def test_words_the_startup_entries(self):
        labels = {3: 'Wed Dec 23, 1:33 PM - After an update', 2: "Wed Dec 23, 1:31 PM - Before 'an' update"}
        worded = restore.plain(GRUB, labels)
        entries = [line for line in worded.splitlines() if line.startswith('menuentry ')]
        # One line per copy that still exists, and no quote can end the title early.
        self.assertEqual(len(entries), 2)
        self.assertIn("menuentry 'Wed Dec 23, 1:33 PM - After an update' ", entries[0])
        self.assertIn("menuentry 'Wed Dec 23, 1:31 PM - Before an update' ", entries[1])
        # The order is the caller's, not grub-btrfs's.
        swapped = restore.plain(GRUB, dict(reversed(list(labels.items()))))
        self.assertLess(swapped.index('1:31 PM'), swapped.index('1:33 PM'))
        # The newest kernel of each copy, exactly as grub-btrfs wrote it.
        self.assertIn('linux "/@snapshots/3/snapshot/boot/vmlinuz-6.12.63+deb13-amd64" root=UUID=DRIVE '
                      'rootflags=defaults,noatime,subvol="@snapshots/3/snapshot" quiet noresume', worded)
        self.assertNotIn('6.12.57+deb13-amd64" root=UUID=DRIVE rootflags=defaults,noatime,subvol="@snapshots/3', worded)
        self.assertNotIn('snapshots/99', worded)
        self.assertNotIn('submenu', worded)
        self.assertEqual(worded.count('{'), worded.count('}'))
        self.assertIsNone(restore.plain("menuentry 'x' { true; }\n", labels))

    def test_offers_copies_made_for_a_reason_first(self):
        # A computer that failed to start many times has many copies of the failure.
        found = [{'number': 100 - index, 'kind': 'startup'} for index in range(20)]
        found += [{'number': 50, 'kind': 'before-update'}, {'number': 49, 'kind': 'automatic'},
                  {'number': 48, 'kind': 'automatic'}, {'number': 47, 'kind': 'automatic'},
                  {'number': 46, 'kind': 'automatic'}, {'number': 45, 'kind': 'named'}]
        self.assertEqual([copy['number'] for copy in restore.offered(found)], [100, 99, 50, 49, 48, 47, 45])
        many = [{'number': number, 'kind': 'before-update'} for number in range(30, 0, -1)]
        self.assertEqual(len(restore.offered(many)), 12)

    def test_friendly_dates(self):
        self.assertEqual(restore.friendly('2026-12-23T13:38:00'), 'Wed Dec 23, 1:38 PM')
        self.assertEqual(restore.friendly('2026-12-03T00:05:00'), 'Thu Dec 3, 12:05 AM')
        self.assertEqual(restore.friendly('soon'), 'soon')


class AptLabelAndDiffTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.state = Path(self.tmp.name, 'run')
        self.kept = Path(self.tmp.name, 'kept')
        self.info = Path(self.tmp.name, 'info')
        self.apps = Path(self.tmp.name, 'apps')
        self.status_file = Path(self.tmp.name, 'status')
        self.config_file = Path(self.tmp.name, 'root-config')
        for folder in (self.state, self.kept, self.info, self.apps):
            folder.mkdir(parents=True)
        self.config_file.write_text('SUBVOLUME="/"\n')
        self.status_file.write_text(
            'Package: firefox\nStatus: install ok installed\nVersion: 120.0\n\n'
            'Package: gnome-chess\nStatus: install ok installed\nVersion: 1:43.0\n\n'
        )
        self.machine = Machine()
        self.machine.kept = str(self.kept)
        for name, value in (
            ('CONFIG', str(self.config_file)),
            ('STATE', str(self.state)),
            ('KEPT', str(self.kept)),
            ('DPKG_STATUS', str(self.status_file)),
            ('LOG', str(Path(self.tmp.name, 'log'))),
            ('run', self.machine.run),
            ('mounted', self.machine.mounted),
        ):
            patcher = mock.patch.object(restore, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def run_hook(self, text, state=None):
        env = dict(
            os.environ,
            LUMEN_RESTORE_STATE=str(state or self.state),
            LUMEN_RESTORE_KEPT=str(self.kept),
            LUMEN_RESTORE_DPKG_STATUS=str(self.status_file),
            LUMEN_RESTORE_DPKG_INFO=str(self.info),
            LUMEN_RESTORE_APPLICATIONS=str(self.apps),
        )
        return subprocess.run(
            [sys.executable, '-IB', str(HERE / '81lumenstep-restore-label')],
            input=text,
            text=True,
            capture_output=True,
            env=env,
        )

    def call_restore(self, *args):
        out = io.StringIO()
        with mock.patch('sys.argv', ['restore', *args]), redirect_stdout(out):
            status = restore.main()
        return status, [json.loads(line) for line in out.getvalue().splitlines()]

    def test_hook_parses_apt_v2_updates_and_skips_configure(self):
        (self.kept / '1').mkdir()
        hook_input = (
            'VERSION 2\n'
            'APT::Architecture=amd64\n'
            '\n'
            'libfoo1 1.0 < 1.1 /var/cache/apt/archives/libfoo1_1.1_amd64.deb\n'
            'firefox 120.0 < 121.0 /var/cache/apt/archives/firefox_121.0_amd64.deb\n'
            'firefox 121.0 = 121.0 **CONFIGURE**\n'
            'libbar2 2.0 < 2.1 /var/cache/apt/archives/libbar2_2.1_amd64.deb\n'
            'libbaz3 3.0 < 3.1 /var/cache/apt/archives/libbaz3_3.1_amd64.deb\n'
            'tzdata 2026a < 2026b /var/cache/apt/archives/tzdata_2026b_all.deb\n'
        )
        res = self.run_hook(hook_input)
        self.assertEqual(res.returncode, 0)
        saved = json.loads((self.state / 'next-apt.json').read_text())
        self.assertEqual(saved['after_snapshot'], 1)
        self.assertEqual(saved['label'], 'Before updating Firefox and 4 packages')
        self.assertEqual(saved['changes']['updated'], ['libfoo1', 'Firefox', 'libbar2', 'libbaz3', 'tzdata'])

        with mock.patch.object(os, 'geteuid', lambda: 0):
            (self.kept / '2').mkdir()
            status, (report,) = self.call_restore('list')
        self.assertEqual(status, 0)
        pre = next(copy for copy in report['copies'] if copy['number'] == 2)
        self.assertEqual(pre['label'], 'Before updating Firefox and 4 packages')
        self.assertEqual(pre['changes']['updated'][1], 'Firefox')
        self.assertTrue((self.kept / '2/apt.json').is_file())
        self.assertFalse((self.state / 'next-apt.json').exists())

    def test_hook_parses_apt_v3_removal_and_v1_install(self):
        v3 = (
            'VERSION 3\n'
            'APT::Architecture=amd64\n'
            '\n'
            'gnome-chess 1:43.0 amd64 none > - - none **REMOVE**\n'
        )
        self.assertEqual(self.run_hook(v3).returncode, 0)
        saved = json.loads((self.state / 'next-apt.json').read_text())
        self.assertEqual(saved['label'], 'Before removing Chess')
        self.assertEqual(saved['changes'], {'added': [], 'updated': [], 'removed': ['Chess']})

        v1 = '/var/cache/apt/archives/lumenstep-notes_1.2.0_amd64.deb\n'
        self.assertEqual(self.run_hook(v1).returncode, 0)
        saved = json.loads((self.state / 'next-apt.json').read_text())
        self.assertEqual(saved['label'], 'Before installing Notes')
        self.assertEqual(saved['changes'], {'added': ['Notes'], 'updated': [], 'removed': []})

    def test_hook_resolves_desktop_file_name_and_never_fails_apt(self):
        desktop = self.apps / 'example-paint.desktop'
        desktop.write_text('[Desktop Entry]\nName=Paint Studio\nNoDisplay=false\n')
        (self.info / 'example-paint.list').write_text('/usr/share/applications/example-paint.desktop\n')
        res = self.run_hook('/var/cache/apt/archives/example-paint_2.0_amd64.deb\n')
        self.assertEqual(res.returncode, 0)
        saved = json.loads((self.state / 'next-apt.json').read_text())
        self.assertEqual(saved['label'], 'Before installing Paint Studio')

        # Broken input and unwritable state path still exit 0.
        self.assertEqual(self.run_hook('VERSION 3\n\ngarbage line\n').returncode, 0)
        unwritable = Path(self.tmp.name, 'file-not-dir')
        unwritable.write_text('x')
        self.assertEqual(self.run_hook('/tmp/foo_1.0_amd64.deb\n', state=unwritable).returncode, 0)

    def test_diff_compares_dpkg_status_refuses_symlinks_and_falls_back(self):
        snap_status = self.kept / '2/snapshot/var/lib/dpkg/status'
        snap_status.parent.mkdir(parents=True)
        snap_status.write_text(
            'Package: firefox\nStatus: install ok installed\nVersion: 119.0\n\n'
            'Package: gnome-chess\nStatus: install ok installed\nVersion: 1:43.0\n\n'
        )
        self.status_file.write_text(
            'Package: firefox\nStatus: install ok installed\nVersion: 120.0\n\n'
            'Package: lumenstep-notes\nStatus: install ok installed\nVersion: 1.0\n\n'
        )
        status, (report,) = self.call_restore('diff', '2')
        self.assertEqual(status, 0)
        self.assertEqual(report, {
            'event': 'diff',
            'number': 2,
            'added': ['Notes'],
            'updated': ['Firefox'],
            'removed': ['Chess'],
        })

        # Symlink inside snapshot is never followed; falls back to recorded apt.json.
        snap_status.unlink()
        outside = Path(self.tmp.name, 'outside-status')
        outside.write_text('Package: secret-pkg\nStatus: install ok installed\nVersion: 1.0\n\n')
        os.symlink(outside, snap_status)
        (self.kept / '2/apt.json').write_text(json.dumps({
            'label': 'Before updating Firefox',
            'changes': {'added': ['Notes'], 'updated': ['Firefox'], 'removed': []},
        }))
        status, (fallback,) = self.call_restore('diff', '2')
        self.assertEqual(status, 0)
        self.assertEqual(fallback, {
            'event': 'diff',
            'number': 2,
            'added': ['Notes'],
            'updated': ['Firefox'],
            'removed': [],
        })
        self.assertNotIn('secret-pkg', json.dumps(fallback))

        # Missing snapshot returns error JSON.
        status, (missing,) = self.call_restore('diff', '99')
        self.assertEqual((status, missing['event'], missing['code']), (1, 'failed', 'missing'))


if __name__ == '__main__':
    unittest.main()
