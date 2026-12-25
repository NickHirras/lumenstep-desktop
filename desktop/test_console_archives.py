# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise real archive operations in a disposable explorer."""
import curses
import io
import os
from pathlib import Path
import stat
import sys
import tarfile
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_archives as panels
import console_archives_ops as archives
from console_art import Palette
from console_explorer import Explorer
import console_explorer_ops as ops
from console_rich import width


class Fixture(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.root), LUMEN_PICTURES='',
                                     LUMEN_MCP_SESSION_TOKEN='', NO_COLOR='1'))
        self.view = SimpleNamespace(project_root=self.root, screen=Mock(), palette=Palette('mono'),
                                    private_desktop=Mock(return_value=True), append=Mock(), file_context=None,
                                    set_line=Mock(), sweep=Mock(), record=False, panel=None)
        self.enterContext(patch('console_cli.rpc', side_effect=AssertionError))

    def entry(self, path):
        return next(row for row in ops.listing(path.parent)[0] if row.path == path)

    def draw(self, h=12, w=24):
        lines = []
        def put(y, x, text, style='text'):
            self.assertIn(y, range(h))
            self.assertGreaterEqual(x, 0)
            self.assertLess(x+width(text), w)
            lines.append(text)
        self.view.panel.draw(self.view, put, h, w)
        return '\n'.join(lines)

    def key(self, *keys):
        result = None
        for key in keys:
            result = self.view.panel.key(self.view, key)
            if result == 'back':
                self.view.panel.close()
                self.view.panel = None
        return result


class Archives(Fixture):
    def archive(self, *names):
        path = self.root/'Bundle.zip'
        with zipfile.ZipFile(path, 'w') as writer:
            for name in names:
                writer.writestr(name, b'data')
        return self.entry(path)

    def open(self, item, action='browse'):
        self.parent = self.view.panel = Explorer(self.view, [])
        self.parent._load(self.root, item.path)
        self.assertIsNone(panels.open_panel(self.view, self.parent, action))
        return self.view.panel

    def test_browse_cancel_extract_and_refresh(self):
        item = self.archive('Art/Logo.jpg', 'Readme.txt')
        panel = self.open(item)
        self.assertIn('Art/', self.draw())
        self.key('\n')
        self.assertIn('Logo.jpg', self.draw(24, 90))
        self.key('\n')
        self.assertIn('Cancel', self.draw())
        self.key('\t', '\n')
        self.assertFalse((self.root/'Logo.jpg').exists())
        self.key('\x1b', '\x05')
        self.assertIn('Bundle', self.draw(24, 90))
        self.key(' ')
        self.key('\x05', '\t', ' ')
        self.assertIs(self.view.panel, self.parent)
        self.assertEqual(self.parent.current.path, self.root/'Bundle')
        self.assertEqual((self.root/'Bundle/Art/Logo.jpg').read_bytes(), b'data')
        self.assertEqual((self.root/'Bundle/Readme.txt').stat().st_mode & 0o777, 0o600)
        self.assertIsNone(panel.review)
        self.assertNotIn('Bundle', repr(vars(self.view).get('activity')))

    def test_mouse_extract_one_keep_both_and_cancel_to_refreshed_parent(self):
        item = self.archive('Art/Logo.jpg')
        (self.root/'Logo.jpg').write_bytes(b'original')
        self.open(item)
        (self.root/'arrival').touch()
        self.key('\x1b')
        self.assertIn(self.root/'arrival', [row.path for row in self.parent.rows])
        self.open(item)
        self.key('\n', '\n')
        self.draw()
        with patch('curses.getmouse', return_value=(0, 16, 11, 0, curses.BUTTON1_CLICKED)):
            self.key(curses.KEY_MOUSE)
        self.assertEqual((self.root/'Logo (2).jpg').read_bytes(), b'data')
        self.assertEqual((self.root/'Logo.jpg').read_bytes(), b'original')
        self.assertFalse((self.root/'Art').exists())

    def test_all_formats_round_trip_and_implicit_folders(self):
        folder = self.root/'Project'
        (folder/'Empty').mkdir(parents=True)
        (folder/'文.md').write_text('Hello')
        for index, extension in enumerate(archives.FORMATS):
            with self.subTest(extension=extension):
                panel = self.open(self.entry(folder), 'compress')
                self.key(*(['f']*index))
                self.assertEqual(panel.review.extension, extension)
                self.assertIn('f Change format', self.draw())
                self.key('\t', ' ')
                archive = self.root/('Project'+extension)
                panel = self.open(self.entry(archive))
                self.key('\x05')
                destination = panel.review.destination
                self.assertNotEqual(destination, folder)
                self.key('\t', ' ')
                self.assertTrue((destination/'Empty').is_dir())
                self.assertEqual((destination/'文.md').read_text(), 'Hello')

    def test_untrusted_names_types_and_prefix_conflicts(self):
        link = zipfile.ZipInfo('link')
        link.external_attr = (stat.S_IFLNK | 0o777) << 16
        for names in [('..',), ('../outside',), ('a/../b',), ('/escape',), ('a\\b',), ('c:/file',),
                      ('a//b',), ('.env',), ('passwords.txt',), ('work/id_rsa',), ('bad\nname',),
                      ('item', 'item/child'), ('item/child', 'item'), (link,)]:
            with self.subTest(names=names), self.assertRaises(ValueError):
                archives.browse(self.archive(*names))
        path = self.root/'Bad.tar'
        for kind in (tarfile.SYMTYPE, tarfile.LNKTYPE, tarfile.FIFOTYPE, tarfile.CHRTYPE):
            with tarfile.open(path, 'w') as tar:
                info = tarfile.TarInfo('member')
                info.type, info.linkname = kind, 'other'
                tar.addfile(info)
            with self.assertRaises(ValueError):
                archives.browse(self.entry(path))

    def test_bounds_and_corruption_leave_no_staging_or_result(self):
        item = self.archive('one', 'two')
        with patch.object(archives, '_COUNT', 1), self.assertRaises(ValueError):
            archives.browse(item)
        path = self.root/'Bomb.tar.gz'
        with tarfile.open(path, 'w:gz') as tar:
            info = tarfile.TarInfo('large')
            info.size = 8192
            tar.addfile(info, io.BytesIO(bytes(info.size)))
        with patch.object(archives, '_LIMIT', 1024), self.assertRaises(ValueError):
            archives.browse(self.entry(path))
        item.path.write_bytes(item.path.read_bytes().replace(b'data', b'fail'))
        review = archives.extract(archives.browse(self.entry(item.path)))
        with self.assertRaises(ValueError):
            archives.apply(review, Mock())
        self.assertEqual(set(self.root.iterdir()), {item.path, path})

    def test_tar_dot_root_long_name_and_damaged_second_header(self):
        path = self.root/'Site.tar'
        name = 'long-'+'x'*100+'.txt'
        with tarfile.open(path, 'w') as tar:
            folder = tarfile.TarInfo('./')
            folder.type = tarfile.DIRTYPE
            tar.addfile(folder)
            tar.addfile(tarfile.TarInfo('./'+name))
        review = archives.extract(archives.browse(self.entry(path)))
        archives.apply(review, Mock())
        self.assertTrue((self.root/name).is_file())
        data = bytearray(path.read_bytes())
        data[512] ^= 1
        path.write_bytes(data)
        with self.assertRaises(ValueError):
            archives.browse(self.entry(path))

    def test_zip_encryption_and_oversized_member_are_rejected_at_browse(self):
        item = self.archive('one.txt')
        raw = bytearray(item.path.read_bytes())
        central = raw.index(b'PK\x01\x02')
        raw[central+8] |= 1
        item.path.write_bytes(raw)
        with self.assertRaises(ValueError):
            archives.browse(self.entry(item.path))
        with zipfile.ZipFile(item.path, 'w', zipfile.ZIP_DEFLATED) as writer:
            writer.writestr('large', bytes(8192))
        with patch.object(archives, '_LIMIT', 1024), self.assertRaises(ValueError):
            archives.browse(self.entry(item.path))

    def test_review_rechecks_privacy_at_publication_and_source_ancestors(self):
        item = self.archive('one.txt')
        panel = self.open(item)
        self.key('\x05', '\t')
        self.view.private_desktop.side_effect = [True, False, True]
        self.key(' ')
        self.assertEqual(list(self.root.iterdir()), [item.path])
        self.assertIsNone(panel.review)
        folder = self.root/'folder'
        folder.mkdir()
        src = item.path.rename(folder/item.path.name)
        review = archives.compress((self.entry(src),))
        folder.rename(self.root/'other')
        folder.symlink_to(self.root/'other')
        with self.assertRaises(ValueError):
            archives.apply(review, Mock())
        self.assertEqual(list(folder.iterdir()), [src])

    def test_changed_destination_inputs_and_session_are_never_retried(self):
        item = self.archive('one')
        for change in ('collision', 'replacement', 'privacy', 'expiry'):
            with self.subTest(change=change):
                panel = self.open(self.entry(item.path))
                self.key('\x05', '\t')
                if change == 'collision':
                    (self.root/'one').write_text('keep')
                elif change == 'replacement':
                    self.archive('two')
                elif change == 'privacy':
                    self.view.private_desktop.return_value = False
                else:
                    panel.expires = 0
                self.key(' ')
                self.view.private_desktop.return_value = True
                self.assertIsNone(panel.review)
                self.assertFalse((self.root/'two').exists())
                self.assertEqual((self.root/'one').read_text(), 'keep')
                self.assertFalse((self.root/'one (2)').exists())

    def test_compress_rejects_hidden_link_special_or_changed_descendants(self):
        folder = self.root/'Project'
        folder.mkdir()
        child = folder/'Brief'
        child.write_text('before')
        panel = self.open(self.entry(folder), 'compress')
        child.write_text('new')
        self.key('\t', ' ')
        self.assertFalse((self.root/'Project.zip').exists())
        for name, make in (('hidden', lambda p: p.symlink_to(child)), ('.env', Path.touch),
                           ('token.txt', Path.touch), ('pipe', os.mkfifo), ('copy', lambda p: os.link(child, p))):
            make(folder/name)
            with self.assertRaises(ValueError):
                archives.compress((self.entry(folder),))
            (folder/name).unlink()

    def test_privacy_rechecked_before_publication_and_no_replacement(self):
        item = self.archive('doc')
        review = archives.extract(archives.browse(item))
        def race():
            review.destination.write_text('keep')
        with self.assertRaises(ValueError):
            archives.apply(review, race)
        self.assertEqual(review.destination.read_text(), 'keep')
        self.assertEqual(len(list(self.root.iterdir())), 2)
        panel = self.open(item)
        self.view.private_desktop.return_value = False
        panel.refresh()
        self.assertIsNone(panel.browser)
        self.assertIsNone(panel.archive)
        self.assertNotIn('Bundle', self.draw())


if __name__ == '__main__':
    unittest.main()
