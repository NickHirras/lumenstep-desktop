# SPDX-License-Identifier: GPL-2.0-or-later
"""Tests for `system_mcp.py`, its `lumen-mcp` tools and the Files, Activity Monitor and Store bridges.

`python3 test_system_mcp.py wayland` runs the live D-Bus probe inside a headless session.
"""
import bz2
import gzip
import io
import json
import lzma
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import unittest
from unittest.mock import Mock, patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate(integration=__name__ == '__main__' and sys.argv[1:2] == ['wayland'])

import lumen_mcp
from lumen_mcp import MCPController, TIER_DRAFT, TIER_READ, TIER_WRITE, TOOL_BY_NAME, outcomes_for_mcp_tool
import system_mcp

NEW_TOOLS = {
    'files_inspect_archive': {'path': 'a.zip'},
    'files_batch_rename_preview': {'directory': '.', 'prefix': 'x'},
    'files_batch_rename': {'directory': '.', 'prefix': 'x'},
    'activity_get_snapshot': {},
    'store_search_packages': {'query': 'editor'},
    'store_inspect_package': {'package': 'gimp'},
    'store_open_package': {'package': 'gimp'},
}


class SystemMCPCase(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.object(lumen_mcp, 'GLib', None))
        self.base = Path(self.enterContext(tempfile.TemporaryDirectory(prefix='lumen-system-mcp-'))).resolve()
        self.home, self.run = self.base / 'home', self.base / 'run'
        self.folder, self.outside = self.home / 'Photos', self.home / 'Other'
        for path in (self.run, self.folder, self.outside, self.home / '.ssh'):
            path.mkdir(parents=True)
        self.enterContext(patch.dict(os.environ, HOME=str(self.home), LUMEN_RUN=str(self.run),
                                     XDG_RUNTIME_DIR=str(self.run), XDG_STATE_HOME=str(self.home / 'state'),
                                     LUMEN_ASSISTANT_TEST='1'))
        self.receipt = self.home / 'state/lumenstep/batch-rename-undo.json'
        self.ctrl = self.controller(personal=True)
        self.mode, self.approve, self.asked, self.outcomes = 'safe', True, [], []
        self.token = self.session(self.ctrl)

    def controller(self, personal):
        ctrl = MCPController(None, runtime_dir=self.run, pref_path=self.home / 'mcp.json', home_dir=self.home,
                             personal=personal)
        ctrl.set_enabled(True)
        self.addCleanup(ctrl.shutdown)
        # Unit tests never reach the bus of the person running them.
        ctrl._dbus_app_mcp_get_context = Mock(return_value=None)
        ctrl._dbus_app_mcp_perform = Mock(return_value=None)
        ctrl._launch_native_app = Mock(return_value=True)
        return ctrl

    def session(self, ctrl):
        def permission(**request):
            self.asked.append(request)
            return self.approve
        return ctrl.register_session(thread_id='t', mode_getter=lambda: self.mode,
                                     folders_getter=lambda: [str(self.folder)], permission_requester=permission,
                                     outcome_recorder=self.outcomes.append)

    def call(self, name, **args):
        return self.ctrl.execute_tool(name, args, session_token=self.token)

    def files(self, *names, folder=None):
        for name in names:
            ((folder or self.folder) / name).write_text(name)

    def names(self):
        return sorted(p.name for p in self.folder.iterdir())

    def contents(self):
        return {p.name: p.read_text() for p in self.folder.iterdir() if p.is_file() and not p.is_symlink()}


class ToolContractTests(SystemMCPCase):
    def test_tiers(self):
        tiers = {name: TOOL_BY_NAME[name]['tier'] for name in NEW_TOOLS}
        self.assertEqual({n for n, t in tiers.items() if t == TIER_WRITE}, {'files_batch_rename'})
        self.assertEqual({n for n, t in tiers.items() if t == TIER_DRAFT}, {'store_open_package'})
        self.assertEqual({n for n, t in tiers.items() if t == TIER_READ}, set(NEW_TOOLS) - {
            'files_batch_rename', 'store_open_package'})

    def test_lock_rejects_every_tool(self):
        (self.run / 'locked').touch()
        for mode in ('safe', 'full_access'):
            self.mode = mode
            for name, args in NEW_TOOLS.items():
                with self.subTest(name=name, mode=mode), self.assertRaisesRegex(PermissionError, 'locked'):
                    self.call(name, **args)
        self.assertEqual(self.asked, [])

    def test_lock_during_approval_stops_the_rename(self):
        self.files('a.txt')
        self.ctrl._sessions[self.token]['permission_requester'] = lambda **_: (self.run / 'locked').touch() or True
        with self.assertRaisesRegex(PermissionError, 'locked'):
            self.call('files_batch_rename', directory=str(self.folder), prefix='x-')
        self.assertEqual(self.names(), ['a.txt'])

    def test_live_files_context_hides_credentials_in_safe_mode(self):
        key = str(self.home / '.ssh/id_rsa')
        context = dict(active_directory=str(self.home / '.ssh'), current_path=str(self.home / '.ssh'),
                       selected_paths=[key, str(self.folder)], tabs=[dict(path=str(self.home / '.ssh')),
                                                                     dict(path=str(self.folder))])
        self.ctrl._dbus_app_mcp_get_context = Mock(side_effect=lambda _: json.loads(json.dumps(context)))
        self.assertNotIn('.ssh', json.dumps(self.call('files_get_active_window')))
        self.mode = 'full_access'
        self.assertEqual(self.call('files_get_active_window'), context)


class ArchiveTests(SystemMCPCase):
    def zip(self, entries, name='a.zip'):
        with zipfile.ZipFile(self.folder / name, 'w', zipfile.ZIP_DEFLATED) as out:
            for entry, data in entries.items():
                out.writestr(entry, data)
        return str(self.folder / name)

    def tar_bytes(self, entries):
        raw = io.BytesIO()
        with tarfile.open(fileobj=raw, mode='w') as out:
            for entry, data in entries.items():
                info = tarfile.TarInfo(entry)
                if data is None:
                    info.type = tarfile.DIRTYPE
                    out.addfile(info)
                else:
                    info.size = len(data)
                    out.addfile(info, io.BytesIO(data))
        return raw.getvalue()

    def put(self, name, data):
        (self.folder / name).write_bytes(data)
        return str(self.folder / name)

    ENTRIES = {'docs/': None, 'docs/one.txt': 'héllo'.encode(), 'block.txt': b'b' * 1024, 'last.md': b'# End'}

    def test_zip_lists_and_reads_without_extracting(self):
        path = self.zip({'docs/': '', 'docs/one.txt': 'héllo', 'big.csv': 'a,b\n' * 5000})
        before = self.names()
        res = self.call('files_inspect_archive', path=path, entry_path='docs/one.txt')
        self.assertEqual([e['name'] for e in res['entries']], ['docs/', 'docs/one.txt', 'big.csv'])
        self.assertTrue(res['entries'][0]['is_dir'])
        self.assertEqual(res['entries'][2]['size'], 20000)
        self.assertLess(res['entries'][2]['compressed_size'], 1000)
        self.assertEqual((res['entry']['content'], res['entry']['truncated']), ('héllo', False))
        self.assertEqual(self.names(), before)
        self.assertEqual([o['label'] for o in self.outcomes], ['Open in Files'])

    def test_every_tar_compression(self):
        raw = self.tar_bytes(self.ENTRIES)
        for suffix, pack in (('tar', bytes), ('tar.gz', gzip.compress), ('tgz', gzip.compress),
                             ('tar.bz2', bz2.compress), ('tar.xz', lzma.compress)):
            with self.subTest(suffix=suffix):
                path = self.put('a.' + suffix, pack(raw))
                # block.txt fills whole 512-byte blocks and is not last, so the reader must continue past it.
                res = self.call('files_inspect_archive', path=path, entry_path='block.txt')
                self.assertEqual([e['name'].rstrip('/') for e in res['entries']],
                                 ['docs', 'docs/one.txt', 'block.txt', 'last.md'])
                self.assertEqual((res['entry_count'], res['truncated']), (4, False))
                self.assertEqual(res['entry']['content'], 'b' * 1024)

    @unittest.skipUnless(shutil.which('zstd') or shutil.which('bsdtar'), 'needs zstd or bsdtar')
    def test_tar_zst(self):
        plain = self.put('a.tar', self.tar_bytes(self.ENTRIES))
        if shutil.which('zstd'):
            subprocess.run(['zstd', '-q', plain, '-o', plain + '.zst'], check=True)
        else:
            subprocess.run(['bsdtar', '--zstd', '-cf', plain + '.zst', '@' + plain], check=True)
        res = self.call('files_inspect_archive', path=plain + '.zst', entry_path='last.md')
        self.assertEqual(res['entry']['content'], '# End')
        self.assertEqual(len(res['entries']), 4)

    def test_missing_tool_is_explained(self):
        for name in ('a.7z', 'a.tar.zst'):
            path = self.put(name, b'x')
            with patch.object(system_mcp.shutil, 'which', return_value=None), \
                    self.assertRaisesRegex(RuntimeError, 'libarchive-tools'):
                self.call('files_inspect_archive', path=path)

    def test_7z_tool_output(self):
        listing = ('Path = docs\nFolder = +\nSize = 0\n\nPath = docs/a.txt\nFolder = -\nSize = 3\nPacked Size = 7\n\n'
                   'Path = ../evil\nFolder = -\nSize = 1\n').encode()
        calls = []

        def output(command, limit):
            calls.append(command)
            return listing if command[1] == 'l' else b'abc'
        path = self.put('a.7z', b'x')
        with patch.object(system_mcp.shutil, 'which', side_effect=lambda n: '/bin/7z' if n == '7z' else None), \
                patch.object(system_mcp, '_tool_output', side_effect=output):
            res = self.call('files_inspect_archive', path=path, entry_path='docs/a.txt')
        self.assertEqual((res['entry_count'], res['unsafe_entries'], res['entry']['content']), (3, 1, 'abc'))
        self.assertEqual(res['entries'][1]['compressed_size'], 7)
        for command in calls:
            self.assertEqual(command[command.index('--') + 1], path)

    def test_large_entry_is_capped(self):
        size = 40 * 1024 * 1024
        zipped = self.zip({'bomb.txt': b'A' * size})
        tarred = self.put('bomb.tar.gz', gzip.compress(self.tar_bytes({'bomb.txt': b'A' * size}), 1))
        self.assertLess(os.path.getsize(zipped), 100_000)
        for path in (zipped, tarred):
            entry = self.call('files_inspect_archive', path=path, entry_path='bomb.txt')['entry']
            self.assertEqual((len(entry['content']), entry['truncated'], entry['size']), (65536, True, size))

    def test_bomb_limits(self):
        path = self.put('b.tar.gz', gzip.compress(self.tar_bytes(
            {'first.txt': b'ok', 'zeros': b'\0' * 4_000_000, 'after.txt': b'late'})))
        with patch.object(system_mcp, '_MAX_UNPACKED_BYTES', 1_000_000):
            res = self.call('files_inspect_archive', path=path)
            self.assertTrue(res['truncated'])
            self.assertIsNone(res['entry_count'])
            self.assertEqual([e['name'] for e in res['entries']], ['first.txt', 'zeros'])
            with self.assertRaisesRegex(ValueError, 'inspection limit'):
                self.call('files_inspect_archive', path=path, entry_path='after.txt')
        # tarfile would load an extended header of any claimed size in one read.
        header = tarfile.TarInfo('pax')
        header.type, header.size = tarfile.XHDTYPE, 200_000_000
        path = self.put('pax.tar', header.tobuf(tarfile.USTAR_FORMAT) + b'\0' * 4096)
        with self.assertRaisesRegex(ValueError, 'too large'):
            self.call('files_inspect_archive', path=path)
        with patch.object(system_mcp, '_MAX_ZIP_DIRECTORY', 10), self.assertRaisesRegex(ValueError, 'too many'):
            self.call('files_inspect_archive', path=self.zip({'a': 'a'}))

    def test_entry_cap(self):
        entries = {f'{i:03}.txt': b'x' for i in range(230)}
        for path, count in ((self.zip(entries), 230), (self.put('a.tar.gz', gzip.compress(self.tar_bytes(entries))), None)):
            res = self.call('files_inspect_archive', path=path, entry_path='229.txt')
            self.assertEqual((len(res['entries']), res['truncated'], res['entry_count']), (200, True, count))
            self.assertEqual(res['entry']['content'], 'x')

    def test_binary_and_missing_entries(self):
        entries = {'a.bin': b'\x7fELF\0\0', 'dir/': b''}
        for path in (self.zip(entries), self.put('a.tar.gz', gzip.compress(self.tar_bytes({'a.bin': b'a\0', 'dir/': None})))):
            for entry, error in (('a.bin', 'binary'), ('nope', 'No entry'), ('dir/', 'regular')):
                with self.subTest(path=path, entry=entry), self.assertRaisesRegex((ValueError, OSError), error):
                    self.call('files_inspect_archive', path=path, entry_path=entry.rstrip('/') if 'tar' in path else entry)

    def test_traversal_entries_are_flagged(self):
        entries = {'../../.bashrc': b'x', '/etc/passwd': b'x', '..\\evil': b'x', 'C:\\x': b'x', 'a..b/ok': b'x'}
        for path in (self.zip(entries), self.put('a.tar', self.tar_bytes(entries))):
            res = self.call('files_inspect_archive', path=path)
            self.assertEqual(res['unsafe_entries'], 4)
            self.assertEqual([bool(e.get('unsafe')) for e in res['entries']], [True] * 4 + [False])

    def test_scope_and_credentials(self):
        path = self.zip({'home/me/.ssh/id_rsa': 'KEY', 'a.txt': 'a'})
        shutil.copy(path, self.outside / 'a.zip')
        shutil.copy(path, self.home / '.ssh/a.zip')
        (self.folder / 'link.zip').symlink_to(self.outside / 'a.zip')
        for bad, error in ((self.outside / 'a.zip', 'outside'), (self.folder / 'link.zip', 'outside'),
                           (self.home / '.ssh/a.zip', 'credential')):
            with self.subTest(bad=bad), self.assertRaisesRegex(PermissionError, error):
                self.call('files_inspect_archive', path=str(bad))
        with self.assertRaisesRegex(PermissionError, 'credential'):
            self.call('files_inspect_archive', path=path, entry_path='home/me/.ssh/id_rsa')
        self.mode = 'full_access'
        self.assertEqual(self.call('files_inspect_archive', path=path,
                                   entry_path='home/me/.ssh/id_rsa')['entry']['content'], 'KEY')

    def test_damaged_archives(self):
        for name in ('a.zip', 'a.tar', 'a.tar.gz', 'a.tar.bz2', 'a.tar.xz'):
            with self.subTest(name=name), self.assertRaisesRegex(ValueError, 'damaged'):
                self.call('files_inspect_archive', path=self.put(name, b'not an archive' * 99))
        with self.assertRaisesRegex(ValueError, 'Unsupported'):
            self.call('files_inspect_archive', path=self.put('a.rar', b'x'))


class BatchRenameTests(SystemMCPCase):
    def rename(self, tool='files_batch_rename', **args):
        return self.call(tool, directory=str(self.folder), **args)

    def test_preview_is_free_and_apply_asks(self):
        self.files('IMG_1.jpg', 'IMG_2.jpg', 'notes.txt')
        options = dict(find='IMG_', replace='Trip ', suffix=' edit')
        plan = self.rename('files_batch_rename_preview', **options)
        self.assertEqual(plan['plan'], [dict(old_name='IMG_1.jpg', new_name='Trip 1 edit.jpg'),
                                        dict(old_name='IMG_2.jpg', new_name='Trip 2 edit.jpg')])
        self.assertTrue(plan['dry_run'])
        self.assertEqual((self.asked, self.outcomes), ([], []))
        self.assertEqual(self.names(), ['IMG_1.jpg', 'IMG_2.jpg', 'notes.txt'])
        self.assertFalse(self.receipt.exists())

        self.approve = False
        with self.assertRaisesRegex(PermissionError, 'declined'):
            self.rename(**options)
        self.assertEqual(self.names(), ['IMG_1.jpg', 'IMG_2.jpg', 'notes.txt'])

        self.approve = True
        done = self.rename(**options)
        self.assertEqual(done['plan'], plan['plan'])
        self.assertEqual([r['tool_name'] for r in self.asked], ['files_batch_rename'] * 2)
        self.assertEqual(self.names(), ['Trip 1 edit.jpg', 'Trip 2 edit.jpg', 'notes.txt'])
        self.assertEqual((self.outcomes[0]['label'], self.outcomes[0]['path']), ('Open in Files', str(self.folder)))
        self.assertEqual(self.outcomes[0]['names'], ['Trip 1 edit.jpg', 'Trip 2 edit.jpg'])

    def test_undo_round_trip(self):
        self.files('a.txt', 'b.txt')
        before = self.contents()
        self.rename(prefix='x-')
        self.assertEqual(stat.S_IMODE(self.receipt.stat().st_mode), 0o600)
        record = json.loads(self.receipt.read_text())
        self.assertEqual(record['directory'], str(self.folder))
        self.assertEqual(record['pairs'][0], dict(from_path=str(self.folder / 'a.txt'), to_path=str(self.folder / 'x-a.txt'),
                                                  mtime_ns=(self.folder / 'x-a.txt').stat().st_mtime_ns))
        os.utime(self.folder / 'x-b.txt', ns=(1, 1))
        # A new controller stands for a restarted shell.
        self.ctrl = self.controller(personal=True)
        self.token = self.session(self.ctrl)
        self.assertEqual(self.call('files_batch_rename_preview', undo_last=True)['count'], 2)
        self.assertNotEqual(self.contents(), before)
        undone = self.call('files_batch_rename', undo_last=True)
        self.assertEqual((undone['count'], undone['modified_since']), (2, ['x-b.txt']))
        self.assertEqual(self.contents(), before)
        with self.assertRaisesRegex(ValueError, 'no batch rename'):
            self.call('files_batch_rename', undo_last=True)

    def test_preview_session_keeps_receipt_in_memory(self):
        self.ctrl = self.controller(personal=False)
        self.token = self.session(self.ctrl)
        self.files('a.txt')
        self.rename(prefix='x-')
        self.assertFalse(self.receipt.exists())
        self.call('files_batch_rename', undo_last=True)
        self.assertEqual(self.names(), ['a.txt'])

    def test_chain_and_swap(self):
        self.files('aa', 'bb')
        folder = os.open(self.folder, os.O_RDONLY)
        self.addCleanup(os.close, folder)
        for pairs, want in ((([('aa', 'bb'), ('bb', 'cc')]), {'bb': 'aa', 'cc': 'bb'}),
                            (([('bb', 'cc'), ('cc', 'bb')]), {'cc': 'aa', 'bb': 'bb'}),
                            (([('cc', 'CC')]), {'CC': 'aa', 'bb': 'bb'})):
            system_mcp._check_collisions(pairs, set(self.names()))
            ids = {n: (s.st_dev, s.st_ino) for n in self.names() for s in [(self.folder / n).stat()]}
            system_mcp._apply_renames(folder, pairs, ids)
            self.assertEqual(self.contents(), want)

    def test_chain_through_the_tool(self):
        self.files('p1', 'p12', 'p122')
        done = self.rename(find='$', replace='2', use_regex=True, include_glob='p*')
        self.assertEqual(done['count'], 3)
        self.assertEqual(self.contents(), {'p12': 'p1', 'p122': 'p12', 'p1222': 'p122'})
        self.call('files_batch_rename', undo_last=True)
        self.assertEqual(self.contents(), {n: n for n in ('p1', 'p12', 'p122')})

    def test_numbering_and_glob(self):
        self.files('c.PNG', 'a.png', 'b.png', 'z.txt', *(f'd{i}.png' for i in range(8)))
        plan = self.rename('files_batch_rename_preview', find=r'^.*\.', replace='Trip.', use_regex=True, number_start=1,
                           include_glob='*.png')['plan']
        self.assertEqual([row['new_name'] for row in plan][:3], ['Trip-01.png', 'Trip-02.png', 'Trip-03.PNG'])
        self.assertEqual((len(plan), plan[-1]['new_name']), (11, 'Trip-11.png'))

    def test_collisions_change_nothing(self):
        self.files('a1.txt', 'a2.txt', 'taken.txt')
        self.files('b1.txt')
        before = self.contents()
        for options, error in ((dict(find=r'a\d', replace='same', use_regex=True), 'both be named'),
                               (dict(find='b1', replace='taken'), 'already exists')):
            with self.subTest(options=options), self.assertRaisesRegex((ValueError, OSError), error):
                self.rename(**options)
        (self.folder / 'dir').mkdir()
        with self.assertRaisesRegex(OSError, 'already exists'):
            self.rename(find='b1.txt', replace='dir')
        self.assertEqual(self.contents(), before)
        self.assertFalse(self.receipt.exists())

    def test_unsafe_names(self):
        self.files('a.txt')
        for new in ('../a', 'b/a', 'b\\a', 'a\0b', '..', '.hidden', '', 'a\nb', 'x' * 252 + '.txt'):
            with self.subTest(new=new), self.assertRaises(ValueError):
                self.rename(find='a.txt', replace=new)
        for options in ({}, dict(replace='x'), dict(find='(', use_regex=True), dict(prefix='x', number_start=True),
                        dict(prefix='x', undo_last='false'), dict(find='a', replace=r'\9', use_regex=True)):
            with self.subTest(options=options), self.assertRaises(ValueError):
                self.rename(**options)
        self.assertEqual(self.names(), ['a.txt'])

    def test_runaway_regex_times_out(self):
        self.files('a' * 60 + '!')
        start = time.monotonic()
        with self.assertRaisesRegex(ValueError, 'too long'):
            self.rename(find='(a+)+$', replace='x', use_regex=True)
        self.assertLess(time.monotonic() - start, 10)

    def test_links_hidden_files_and_folders_are_left_alone(self):
        self.files('a.txt', '.hidden', 'id_rsa')
        (self.folder / 'sub').mkdir()
        (self.folder / 'link').symlink_to(self.outside)
        self.assertEqual(self.rename(prefix='x-')['count'], 1)
        self.assertEqual(self.names(), ['.hidden', 'id_rsa', 'link', 'sub', 'x-a.txt'])

    def test_folder_scope(self):
        self.files('a.txt', folder=self.outside)
        self.files('config', folder=self.home / '.ssh')
        (self.folder / 'link').symlink_to(self.outside)
        for mode, target in (('safe', self.outside), ('safe', self.folder / 'link'), ('safe', self.home / '.ssh'),
                             ('full_access', self.home / '.ssh'), ('full_access', str(self.folder / 'link') + '/')):
            self.mode = mode
            with self.subTest(mode=mode, target=target), self.assertRaises(PermissionError):
                self.call('files_batch_rename', directory=str(target), prefix='x-')
        self.assertEqual([p.name for p in self.outside.iterdir()], ['a.txt'])

    def test_undo_checks_scope_and_targets(self):
        self.files('a.txt', 'b.txt')
        self.rename(prefix='x-')
        saved = self.receipt.read_text()
        # Another thread without this folder cannot undo here.
        self.ctrl._sessions[self.token]['folders_getter'] = lambda: [str(self.outside)]
        with self.assertRaisesRegex(PermissionError, 'outside'):
            self.call('files_batch_rename', undo_last=True)
        self.ctrl._sessions[self.token]['folders_getter'] = lambda: [str(self.folder)]
        with self.assertRaisesRegex(PermissionError, 'outside'):
            self.call('files_batch_rename', undo_last=True, directory=str(self.outside))

        (self.folder / 'x-b.txt').unlink()
        (self.folder / 'x-b.txt').symlink_to('/etc/passwd')
        with self.assertRaisesRegex(PermissionError, 'regular file'):
            self.call('files_batch_rename', undo_last=True)
        (self.folder / 'x-b.txt').unlink()
        with self.assertRaisesRegex(FileNotFoundError, 'no longer'):
            self.call('files_batch_rename', undo_last=True)
        self.files('x-b.txt', 'a.txt')
        with self.assertRaisesRegex(FileExistsError, 'already exists'):
            self.call('files_batch_rename', undo_last=True)
        self.assertEqual(self.names(), ['a.txt', 'x-a.txt', 'x-b.txt'])

        # An edited receipt cannot reach another folder.
        self.receipt.write_text(saved.replace(str(self.folder / 'a.txt'), str(self.outside / 'a.txt')))
        with self.assertRaisesRegex(ValueError, 'damaged'):
            self.call('files_batch_rename', undo_last=True)
        self.receipt.chmod(0o644)
        with self.assertRaisesRegex(ValueError, 'no batch rename'):
            self.call('files_batch_rename', undo_last=True)

    def test_failure_rolls_back(self):
        self.files('a', 'b', 'c')
        self.rename(find='c', replace='d')
        receipt = self.receipt.read_text()
        real, calls = system_mcp._rename_noreplace, []

        def failing(folder, old, new):
            calls.append(old)
            if len(calls) == 2:
                raise OSError(5, 'Input/output error', new)
            real(folder, old, new)
        with patch.object(system_mcp, '_rename_noreplace', side_effect=failing), \
                self.assertRaisesRegex(RuntimeError, 'Nothing was renamed'):
            self.rename(prefix='x-')
        self.assertEqual(self.names(), ['a', 'b', 'd'])
        self.assertEqual(self.receipt.read_text(), receipt)
        with patch.object(system_mcp.RenameUndoStore, 'save', side_effect=OSError('disk full')), self.assertRaises(OSError):
            self.rename(prefix='x-')
        self.assertEqual(self.names(), ['a', 'b', 'd'])

    def test_rename_never_replaces(self):
        self.files('a', 'b')
        folder = os.open(self.folder, os.O_RDONLY)
        self.addCleanup(os.close, folder)
        with self.assertRaises(FileExistsError):
            system_mcp._rename_noreplace(folder, 'a', 'b')
        self.assertEqual(self.contents(), {'a': 'a', 'b': 'b'})


class ActivityTests(SystemMCPCase):
    def fixture(self):
        proc, sysfs = self.base / 'proc', self.base / 'sys'
        for path, text in {
            proc / 'loadavg': '1.50 0.75 0.25 2/300 999\n',
            proc / 'stat': 'cpu  100 0 100 700 100 0 0 0 0 0\ncpu0 1 1 1 1\n',
            proc / 'meminfo': 'MemTotal: 1000 kB\nMemAvailable: 400 kB\nSwapTotal: 100 kB\nSwapFree: 75 kB\n',
            proc / '10/stat': '10 (my (odd) app) S 1 1 1 0 0 0 0 0 0 0 50 25 0 0 20 0 1 0 77 9999 20 0\n',
            proc / '10/cmdline': 'app\0--token\0hunter2\0--api-key=abc123\0run\0',
            proc / '11/stat': '11 (small) S 1 1 1 0 0 0 0 0 0 0 1 1 0 0 20 0 1 0 78 9999 10 0\n',
            proc / '11/cmdline': 'small\0',
            sysfs / 'class/thermal/thermal_zone0/temp': '61500\n',
            sysfs / 'class/thermal/thermal_zone0/type': 'x86_pkg_temp\n',
            sysfs / 'class/thermal/thermal_zone1/temp': 'broken\n',
            sysfs / 'class/drm/card0/device/power/runtime_status': 'suspended\n',
            sysfs / 'class/drm/card0/device/gpu_busy_percent': '99\n',
            sysfs / 'class/drm/card1/device/gpu_busy_percent': '42\n',
            sysfs / 'class/drm/card1/device/mem_info_vram_used': '1024\n',
            sysfs / 'class/drm/card1-DP-1/device/gpu_busy_percent': '7\n',
        }.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text)
        return dict(proc_root=proc, sys_root=sysfs, interval=0)

    def test_parses_fixture(self):
        roots = self.fixture()

        def advance(_):
            (roots['proc_root'] / 'stat').write_text('cpu  150 0 100 750 100 0 0 0 0 0\n')
            stat_file = roots['proc_root'] / '10/stat'
            stat_file.write_text(stat_file.read_text().replace(' 50 25 ', ' 70 30 '))
        with patch.object(system_mcp.time, 'sleep', side_effect=advance):
            res = system_mcp.get_activity_snapshot(5, **roots)
        self.assertEqual(res['load_average'], [1.5, 0.75, 0.25])
        self.assertEqual(res['cpu_percent'], 50.0)
        self.assertEqual((res['memory']['used_bytes'], res['memory']['swap_used_bytes']), (600 * 1024, 25 * 1024))
        self.assertEqual(res['thermal'], [dict(zone='x86_pkg_temp', celsius=61.5)])
        self.assertEqual(res['gpus'], [dict(card='card0', suspended=True),
                                       dict(card='card1', suspended=False, busy_percent=42, vram_used_bytes=1024,
                                            vram_total_bytes=None)])
        top = res['top_processes'][0]
        self.assertEqual((top['pid'], top['name'], top['cpu_percent']), (10, 'my (odd) app', 25.0))
        self.assertEqual(top['rss_bytes'], 20 * os.sysconf('SC_PAGE_SIZE'))
        self.assertEqual(top['cpu_core_percent'], 25.0)  # One processor is listed, or none.
        # With four, the same share of the computer is a whole core. The machine's figure does not move.
        def advance_four(_):
            (roots['proc_root'] / 'stat').write_text(
                'cpu  200 0 100 800 100 0 0 0 0 0\n' + ''.join(f'cpu{n} 0 0 0 0 0 0 0 0\n' for n in range(4)))
            stat_file = roots['proc_root'] / '10/stat'
            stat_file.write_text(stat_file.read_text().replace(' 70 30 ', ' 90 35 '))
        with patch.object(system_mcp.time, 'sleep', side_effect=advance_four):
            four = system_mcp.get_activity_snapshot(5, **roots)
        self.assertEqual((four['top_processes'][0]['cpu_percent'], four['top_processes'][0]['cpu_core_percent']),
                         (25.0, 100.0))
        self.assertIn('one core in full use as 100', four['units'])
        self.assertEqual(top['command'], 'app --token [redacted] --api-key=[redacted] run')
        self.assertEqual(system_mcp.get_activity_snapshot(1, **roots)['top_processes'][0]['pid'], 10)
        # A filter matches what is shown, so it cannot confirm a guessed secret.
        self.assertEqual(system_mcp.get_activity_snapshot(5, query='hunter', **roots)['top_processes'], [])
        self.assertEqual(len(system_mcp.get_activity_snapshot(5, query='SMALL', **roots)['top_processes']), 1)

    def test_missing_sources_are_optional(self):
        res = system_mcp.get_activity_snapshot(proc_root=self.base / 'x', sys_root=self.base / 'x', interval=0)
        self.assertTrue(res['ok'])
        self.assertEqual((res['gpus'], res['thermal'], res['top_processes']), ([], [], []))

    def test_redaction(self):
        secret = 'S3cr3tValue99'
        for command in (['x', '--token', secret], ['x', f'--api-key={secret}'], ['x', f'--password=a {secret} b'],
                        ['x', f'--db-passwd={secret}'], [f'API_TOKEN={secret}', 'x'], ['x', f'Bearer {secret}'],
                        ['bash', '-c', f"curl -H 'Authorization: Bearer {secret}' https://x.test"],
                        ['bash', '-c', f'tool --client-secret {secret} go'], ['git', f'https://me:{secret}@host/r.git'],
                        ['git', f'https://{secret}@host/r.git'], ['psql', f'postgres://u:p@{secret}@db/x'],
                        ['curl', '-u', f'me:{secret}'], ['curl', f'https://x.test/?a=1&access_token={secret}&b=2'],
                        ['mysql', f'-p{secret}'], ['sshpass', '-p', secret, 'ssh'], ['x', f'ghp_{secret}'],
                        ['x', '-H', f'X-Api-Key: {secret}'], f'node server --auth-token {secret}'):
            with self.subTest(command=command):
                text = system_mcp.redact_command(command)
                self.assertNotIn(secret, text)
                self.assertIn('[redacted]', text)
        for plain in ('git log --author Nick --oneline', 'python3 -m http.server 8000', 'vim /home/me/tokens.md'):
            self.assertEqual(system_mcp.redact_command(plain.split()), plain)

    def test_tool_merges_live_context(self):
        self.ctrl._dbus_app_mcp_get_context = Mock(return_value=dict(app='LumenActivity', active_tab='processes'))
        res = self.call('activity_get_snapshot', limit=3, query='python')
        self.ctrl._dbus_app_mcp_get_context.assert_called_once_with('org.lumenstep.activity')
        self.assertEqual(res['activity_monitor']['active_tab'], 'processes')
        self.assertLessEqual(len(res['top_processes']), 3)
        self.assertEqual(self.outcomes, [dict(label='Open Activity Monitor', action='open_activity', icon='sliders',
                                              query='python')])
        for limit in (0, 26, True, '5'):
            with self.subTest(limit=limit), self.assertRaises(ValueError):
                self.call('activity_get_snapshot', limit=limit)


class StoreTests(SystemMCPCase):
    SHOW = ('Package: demo-tool\nVersion: 1.2-3\nInstalled-Size: 10\nSection: utils\nSize: 2048\n'
            'Description-en: Demo\n First line.\n .\n Second line.\n\n'
            'Package: demo-lib\nVersion: 2\nDescription-en: Library\n\n')

    def fake_apt(self, command):
        self.commands.append(command)
        if command[0] == 'dpkg-query':
            return 'ii \tdemo-tool\t1.2-2\nrc \tdemo-lib\t1\n'
        return 'demo-lib - Library\ndemo-tool - Demo\n' if command[1] == 'search' else self.SHOW

    def test_lookup(self):
        self.commands = []
        with patch.object(system_mcp, '_apt', side_effect=self.fake_apt):
            found = self.call('store_search_packages', query='demo tool')
            info = self.call('store_inspect_package', package='demo-tool')
            with self.assertRaisesRegex(LookupError, 'No package'):
                self.call('store_inspect_package', package='absent')
            self.call('store_search_packages', query='g++ 1.0')
        self.assertEqual([p['package'] for p in found['packages']], ['demo-tool', 'demo-lib'])
        self.assertEqual([p['installed'] for p in found['packages']], [True, False])
        self.assertEqual({k: info[k] for k in ('version', 'installed_version', 'summary', 'description', 'section', 'size')},
                         dict(version='1.2-3', installed_version='1.2-2', summary='Demo', section='utils', size=2048,
                              description='First line.\n\nSecond line.'))
        self.assertTrue(all('--' in c for c in self.commands))
        self.assertIn(['apt-cache', 'search', '--', r'g\+\+', r'1\.0'], self.commands)
        self.assertEqual({c[0] for c in self.commands}, {'apt-cache', 'dpkg-query'})

    def test_names_are_validated(self):
        bad = ('-o', '--option', 'a;id', 'a b', '$(id)', '`id`', 'a|b', 'A', '../x', 'a/b', 'a:i386', 'a=1', '', 'a\n',
               'a' * 129, None, 5, ['a'])
        with patch.object(system_mcp, '_apt') as apt:
            for name in bad:
                for tool in ('store_inspect_package', 'store_open_package'):
                    with self.subTest(tool=tool, name=name), self.assertRaises(ValueError):
                        self.call(tool, package=name)
            for query in ('-o', '--option', 'a;id', '$(id)', '`id`', '.*', '(a+)+', '', None):
                with self.subTest(query=query), self.assertRaises(ValueError):
                    self.call('store_search_packages', query=query)
        apt.assert_not_called()
        self.ctrl._dbus_app_mcp_perform.assert_not_called()
        self.ctrl._launch_native_app.assert_not_called()

    @unittest.skipUnless(shutil.which('apt-cache'), 'needs APT')
    def test_real_metadata(self):
        res = self.call('store_inspect_package', package='bash')
        self.assertTrue(res['installed'])
        self.assertTrue(res['version'] and res['summary'])

    def test_open_only_navigates(self):
        res = self.call('store_open_package', package='gimp')
        self.ctrl._dbus_app_mcp_perform.assert_called_once_with('org.lumenstep.store', 'open_package', dict(package='gimp'))
        self.ctrl._launch_native_app.assert_called_once_with('Store', ['-Package', 'gimp'], fallback_script='store/start')
        self.assertTrue(res['ok'])
        self.assertEqual(self.outcomes, [dict(label='View gimp in Store', action='open_store', package='gimp', icon='grid')])
        self.assertEqual(self.asked, [])
        # A refusal from an open Store window is passed on without a second launch or a chip.
        self.ctrl._dbus_app_mcp_perform.return_value = dict(ok=False, error='busy')
        self.assertFalse(self.call('store_open_package', package='gimp')['ok'])
        self.assertEqual((self.ctrl._launch_native_app.call_count, len(self.outcomes)), (1, 1))

    def test_store_bridge_has_no_route_to_a_transaction(self):
        source = (Path(__file__).resolve().parent.parent / 'store/StoreViews.m')
        if not source.is_file():
            self.skipTest('needs the source tree')
        body = source.read_text().split('- (NSDictionary *)bridgePerform:', 1)[1].split('\n@end', 1)[0]
        for word in ('change:', 'remove:', 'installFwupd', 'updateFirmware', 'updateAll', 'UpdateAll', 'showReview', 'submitForm',
                     'pkexec', 'sudo', 'helper', 'backend', 'checkForUpdates', 'ListRefresh', 'performSelector',
                     'NSSelectorFromString', 'beginJob'):
            self.assertNotIn(word, body)


class OutcomeTests(SystemMCPCase):
    def setUp(self):
        super().setUp()
        from assistant_broker import AssistantBroker

        self.desktop = Mock()
        self.desktop.mcp.config.enabled = False
        self.perform = self.desktop.mcp._dbus_app_mcp_perform
        self.perform.return_value = None
        self.broker = AssistantBroker(self.desktop, runtime_dir=self.run, out_dir=self.base, home_dir=self.home,
                                      pref_path=self.home / 'assistant.json', threads_path=self.home / 'threads',
                                      personal=True)
        self.addCleanup(self.broker.shutdown)
        self.tid = self.broker.threads[0]['id']

    def activate(self, **outcome):
        return self.broker.activate_outcome(self.tid, outcome)

    def test_open_in_files(self):
        self.files('new.txt')
        chip, = outcomes_for_mcp_tool('files_batch_rename', {}, dict(
            ok=True, directory=str(self.folder), plan=[dict(old_name='a', new_name='new.txt')]))
        self.assertTrue(self.activate(**chip)['ok'])
        self.desktop.open.assert_called_once_with('Files', args=[str(self.folder)])
        self.perform.return_value = dict(ok=True)
        self.activate(**chip)
        self.perform.assert_called_with('org.lumenstep.files', 'select_items', dict(names=['new.txt']))
        self.assertEqual(self.desktop.open.call_count, 1)
        self.assertFalse(self.activate(action='open_files', path=str(self.folder / 'gone.zip'))['ok'])

    def test_open_activity_monitor(self):
        self.activate(action='open_activity')
        self.desktop.open.assert_called_with('Activity Monitor', args=None)
        self.activate(action='open_activity', query='chrome')
        self.perform.assert_called_with('org.lumenstep.activity', 'set_filter', dict(query='chrome'))
        self.desktop.open.assert_called_with('Activity Monitor', args=['-Search', 'chrome'])

    def test_view_in_store(self):
        self.activate(action='open_store', package='gimp')
        self.perform.assert_called_with('org.lumenstep.store', 'open_package', dict(package='gimp'))
        self.desktop.open.assert_called_once_with('Store', args=['-Package', 'gimp'])
        self.perform.return_value = dict(ok=False, error='Store is busy.')
        with self.assertRaisesRegex(RuntimeError, 'busy'):
            self.activate(action='open_store', package='gimp')
        self.assertFalse(self.activate(action='open_store', package='--option')['ok'])

    def test_packages_get_separate_chips(self):
        self.broker.threads[0]['messages'].append(dict(id='m', role='assistant', text=''))
        for pkg in ('gimp', 'krita', 'gimp'):
            for chip in outcomes_for_mcp_tool('store_open_package', {}, dict(ok=True, package=pkg)):
                self.broker._record_turn_outcome(self.tid, 'm', chip)
        self.assertEqual([o['package'] for o in self.broker.threads[0]['messages'][-1]['outcomes']], ['gimp', 'krita'])


def run_live_bridge_test() -> None:
    """Drive GetContext and Perform in the three real apps on a private session bus."""
    run_dir = Path(os.environ['LUMEN_RUN'])
    folder = Path.home() / 'Documents/Bridge'
    folder.mkdir(parents=True)
    for name in ('IMG_1.txt', 'IMG_2.txt', 'keep.md'):
        (folder / name).write_text(name)
    with zipfile.ZipFile(folder / 'pack.zip', 'w') as out:
        out.writestr('inside.txt', 'inside')

    common = ['-GSBackend', 'libgnustep-wayland', '-GSTheme', '/work/build/Lumen.theme', '-GSSuppressAppIcon', 'YES',
              '-NSInterfaceStyleDefault', 'NSWindows95InterfaceStyle', '-NSMenuInterfaceStyle', 'NSWindows95InterfaceStyle']
    env = dict(os.environ, LUMEN_PERSONAL='1', LUMEN_STORE_OFFLINE='1', LUMEN_STORE_PREVIEW='1',
               LUMEN_STORE_TEST='1')
    env.pop('LUMEN_APP_ID', None)
    procs = [subprocess.Popen(['/opt/lumen/gpbs', '--no-fork'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)]
    for app in ('Files', 'Store', 'Activity'):
        # Activity Monitor names itself, because the desktop shell starts it without an ID.
        own = {} if app == 'Activity' else dict(LUMEN_APP_ID='org.lumenstep.' + app.lower())
        with open(f'/out/{app}.log', 'w') as log:
            # The outcome chip passes a filter this way when the monitor is closed.
            extra = ['-Search', 'Lumen'] if app == 'Activity' else []
            procs.append(subprocess.Popen([f'/opt/Lumen{app}.app/Lumen{app}', *common, *extra], env=dict(env, **own),
                                          stdout=log, stderr=log))

    ctrl = MCPController(None, runtime_dir=run_dir, personal=False)
    ctrl.set_enabled(True)
    chips = []
    token = ctrl.register_session(thread_id='live', mode_getter=lambda: 'safe', folders_getter=lambda: [str(folder)],
                                  permission_requester=lambda **_: True, outcome_recorder=chips.append)

    def tool(name, **args):
        return ctrl.execute_tool(name, args, session_token=token)

    def context(app):
        return ctrl._dbus_app_mcp_get_context('org.lumenstep.' + app) or {}

    def perform(app, op, **args):
        res = ctrl._dbus_app_mcp_perform('org.lumenstep.' + app, op, args)
        print(app, op, json.dumps(res)[:400], flush=True)
        return res

    def wait(app, ready, what, seconds=20):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            seen = context(app)
            if seen and ready(seen):
                return seen
            time.sleep(0.15)
        raise AssertionError(f'{app}: {what}: {context(app)}')

    try:
        # A package requested while the catalog loads opens once it is ready.
        wait('store', lambda c: c.get('app'), 'no context')
        assert perform('store', 'open_package', package='bash')['selected_package'] == 'bash'

        # --- Files ---
        first = wait('files', lambda c: c.get('current_path'), 'no context')
        assert first['ok'] and first['app'] == 'LumenFiles' and first['archive_mode'] is False, first
        assert first['view_mode'] in ('list', 'grid', 'columns') and first['tabs'], first
        assert perform('files', 'open_folder', path=str(folder))['ok']
        assert context('files')['current_path'] == str(folder)
        assert not perform('files', 'open_folder', path=str(folder / 'missing'))['ok']
        assert not perform('files', 'open_folder', path=str(folder / 'keep.md'))['ok']
        assert not perform('files', 'open_folder', path='/etc')['ok']
        assert context('files')['current_path'] == str(folder)
        assert perform('files', 'select_items', names=['IMG_1.txt', 'keep.md', 'nope'])['missing'] == 1
        assert sorted(Path(p).name for p in context('files')['selected_paths']) == ['IMG_1.txt', 'keep.md']
        assert perform('files', 'select_items', paths=[str(folder / 'IMG_2.txt')])['ok']
        assert context('files')['selected_paths'] == [str(folder / 'IMG_2.txt')]
        assert not perform('files', 'select_items', names=['nope'])['ok']
        done = tool('files_batch_rename', directory=str(folder), find='IMG_', replace='Trip ')
        assert done['count'] == 2 and chips[-1]['label'] == 'Open in Files', done
        assert perform('files', 'select_items', names=chips[-1]['names'])['ok']
        assert perform('files', 'open_folder', path=str(folder / 'pack.zip'))['ok']
        inside = tool('files_get_active_window')
        assert inside['archive_mode'] is True and 'pack.zip' in inside['current_path'], inside
        assert perform('files', 'select_items', names=['inside.txt'])['ok']
        assert not perform('files', 'shell', cmd='id')['ok']

        # --- Activity Monitor ---
        live = wait('activity', lambda c: c.get('process_count'), 'no sample')
        assert live['ok'] and live['app'] == 'LumenActivity' and live['active_tab'] == 'processes', live
        assert live['search_filter'] == 'Lumen', live
        assert live['paused'] is False and live['memory_used_bytes'] > 0 and 0 < len(live['top_processes']) <= 10, live
        assert live['live'] is True and live['reading_age_seconds'] < 60 and live['reading_time'].endswith('Z'), live
        assert perform('activity', 'set_tab', tab='System')['active_tab'] == 'system'
        # The names the views had before are still understood.
        assert perform('activity', 'set_tab', tab='Overview')['active_tab'] == 'processes'
        assert perform('activity', 'set_tab', tab='Resources')['active_tab'] == 'system'
        # Power is there only where something could be measured.
        assert set(live['top_processes'][0]) - {'power_score', 'power_watts', 'power_watts_below'} == {
            'pid', 'name', 'cpu_percent', 'cpu_core_percent', 'rss_bytes'}, live
        assert 'cpu_core_percent' in live['units'], live
        filtered = perform('activity', 'set_filter', query='LumenFiles')
        assert filtered['active_tab'] == 'processes' and filtered['search_filter'] == 'LumenFiles', filtered
        assert [p['name'] for p in filtered['top_processes']] == ['LumenFiles'], filtered
        victim = filtered['top_processes'][0]['pid']
        for op in ('kill', 'signal', 'force_quit', 'set_nice'):
            assert not perform('activity', op, pid=victim, signal=9)['ok']
        assert not perform('activity', 'set_tab', tab='nope')['ok']
        assert procs[1].poll() is None and procs[1].pid == victim
        snap = tool('activity_get_snapshot', query='LumenFiles')
        assert snap['activity_monitor']['search_filter'] == 'LumenFiles', snap
        assert [p['pid'] for p in snap['top_processes']] == [victim], snap

        # --- Store ---
        shop = wait('store', lambda c: c.get('catalog_ready'), 'catalog did not load', 40)
        assert shop['ok'] and shop['app'] == 'LumenStore' and shop['preview_only'] is True, shop
        assert shop['selected_package'] == 'bash', shop
        found = perform('store', 'search_packages', query='bash')
        assert found['search_query'] == 'bash' and found['result_count'] > 0, found
        opened = tool('store_open_package', package='bash')
        assert opened['selected_package'] == 'bash' and chips[-1]['label'] == 'View bash in Store', opened
        assert not perform('store', 'open_package', package='no-such-package-here')['ok']
        assert not perform('store', 'open_package', package='--option')['ok']
        for op in ('install', 'remove', 'upgrade', 'update_firmware'):
            assert not perform('store', op, package='bash')['ok']
        assert perform('store', 'open_firmware')['active_section'] == 'Firmware'
        helpers = subprocess.run(['pgrep', '-x', 'pkexec|lumen-store-hel'], stdout=subprocess.PIPE, text=True)
        assert helpers.returncode == 1, helpers.stdout

        if shutil.which('grim'):
            subprocess.run(['grim', '/out/live.png'], check=False)

        # --- Lock ---
        (run_dir / 'locked').touch()
        for app, op, args in (('files', 'open_folder', dict(path=str(folder))), ('activity', 'set_filter', dict(query='x')),
                              ('store', 'open_package', dict(package='bash'))):
            assert context(app) == dict(ok=False, error='Session is locked.'), app
            assert 'locked' in perform(app, op, **args)['error']
        for name, args in NEW_TOOLS.items():
            try:
                tool(name, **args)
            except PermissionError:
                continue
            raise AssertionError(f'{name} ran while locked')
        (run_dir / 'locked').unlink()
        Path('/out/passed').touch()
        print('LIVE_SYSTEM_MCP_BRIDGE_OK', flush=True)
    finally:
        ctrl.shutdown()
        for proc in procs:
            proc.terminate()
        subprocess.run(['/opt/lumen/labwc-native', '--exit'], check=False)


if __name__ == '__main__':
    if sys.argv[1:2] == ['wayland']:
        run_live_bridge_test()
    else:
        unittest.main()
