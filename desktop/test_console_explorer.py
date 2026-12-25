# SPDX-License-Identifier: GPL-2.0-or-later
"""Run against a disposable home, with no real launches or desktop connection."""
import curses
import os
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
from urllib.parse import quote

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_art import Palette
from console_explorer import Explorer, open_document
import console_explorer_ops as ops
from console_rich import width


class ExplorerTests(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.trash = self.home/'.local/share/Trash'
        self.enterContext(patch.dict(os.environ, HOME=str(self.home), XDG_DATA_HOME=str(self.trash.parent),
                                     LUMEN_MCP_SESSION_TOKEN='', NO_COLOR='1'))
        self.root = self.home/'Studio'
        self.dest = self.root/'Design'
        self.dest.mkdir(parents=True)
        self.one = self.root/"June's notes.md"
        self.two = self.root/'清单.txt'
        self.one.write_text('one')
        self.two.write_text('second')
        self.view = SimpleNamespace(project_root=self.root, screen=Mock(), palette=Palette('mono'),
                                    private_desktop=Mock(return_value=True))
        self.rpc = self.enterContext(patch('console_cli.rpc'))
        self.launch = self.enterContext(patch('console_explorer_ops.subprocess.run'))
        self.panel = Explorer(self.view, [])

    def key(self, *keys):
        for key in keys:
            result = self.panel.key(self.view, key)
        return result

    def draw(self, h=24, w=92):
        lines = []
        def put(y, x, text, style='text'):
            self.assertIn(y, range(h))
            self.assertGreaterEqual(x, 0)
            self.assertLess(x+width(text), w)
            lines.append(text)
        self.panel.draw(self.view, put, h, w)
        return '\n'.join(lines)

    def mouse(self, x, y, event=curses.BUTTON1_CLICKED):
        with patch('curses.getmouse', return_value=(0, x, y, 0, event)):
            return self.key(curses.KEY_MOUSE)

    def test_bounded_tree_never_reads_contents(self):
        sub = self.dest/'Sub'
        sub.mkdir()
        (sub/'brief.txt').write_bytes(b'brief')
        (self.dest/'notes.md').write_text('abc')
        (self.root/'.env').touch()
        (self.root/'secret.txt').touch()
        (self.root/'control\nname').touch()
        (self.root/'link').symlink_to(sub)
        os.mkfifo(self.root/'fifo')
        os.link(self.one, self.root/'hardlink')
        with patch('builtins.open', side_effect=AssertionError):
            self.panel = Explorer(self.view, ['browse', str(self.root)])
            self.assertEqual([r.path for r in self.panel.rows], [self.dest, self.two])
            self.key('i')
            self.assertIn('8 B · 2 files', self.draw())
            self.key(curses.KEY_RIGHT)
            self.assertIn('Sub/', self.draw(12, 24))
            self.key(curses.KEY_RIGHT, curses.KEY_RIGHT)
            self.assertIn('brief.txt', self.draw())
            self.key(curses.KEY_LEFT, curses.KEY_LEFT, curses.KEY_LEFT)
            self.assertNotIn('Sub/', self.draw())
            self.key('\n')
            self.assertEqual(self.panel.folder, self.dest)
            self.key(curses.KEY_LEFT)
            self.assertEqual(self.panel.current.path, self.dest)
            with patch.object(ops, 'SIZE_LIMIT', 1):
                self.key('i')
                self.assertIn('partial', self.draw())
            with patch.object(ops, 'LIST_LIMIT', 1):
                self.key('f')
                self.assertTrue(self.panel.limited)
                self.assertLessEqual(len(self.panel.rows), 1)
        self.rpc.assert_not_called()
        self.launch.assert_not_called()

    def test_open_preview_reveal_and_launch_safety(self):
        self.assertEqual(self.key(curses.KEY_DOWN, ' '), ('preview', str(self.one)))
        self.launch.assert_not_called()
        self.key('r')
        self.rpc.assert_called_once_with(['files', str(self.one)])
        self.draw()
        self.mouse(9, 5, curses.BUTTON1_DOUBLE_CLICKED)
        self.assertEqual(self.launch.call_args.args[0], ['/usr/bin/gio', 'open', '--', str(self.one)])
        old = self.panel.current.identity
        replacement = self.root/'replacement'
        replacement.write_text('replacement')
        replacement.replace(self.one)
        with self.assertRaises(ValueError):
            open_document(self.one, old)
        self.assertIsNone(self.key(' '))
        self.assertIn('changed', self.panel.note)
        self.one.chmod(0o700)
        with self.assertRaises(ValueError):
            open_document(self.one)
        launcher = self.root/'Test.desktop'
        launcher.touch()
        with self.assertRaises(ValueError):
            open_document(launcher)
        self.assertEqual(self.launch.call_count, 1)

    def test_click_and_keyboard_selection_menu_and_move(self):
        self.draw()
        self.mouse(6, 4)
        self.assertIn('No visible', self.draw())
        self.mouse(8, 5)
        self.mouse(8, 6, curses.BUTTON1_CLICKED | curses.BUTTON_SHIFT)
        self.assertEqual(len(self.panel.selected), 2)
        self.mouse(8, 5, curses.BUTTON3_CLICKED)
        self.assertIn('2 selected', self.draw())
        self.key('\x1b', 'm')
        self.draw()
        self.mouse(8, 4)
        self.assertEqual(self.panel.text, str(self.dest))
        self.mouse(12, 22)
        self.assertIsNotNone(self.panel.review)
        self.assertIn('June', self.draw())
        self.assertTrue(self.one.exists())
        self.mouse(88, 23)
        self.assertEqual((self.dest/self.one.name).read_text(), 'one')
        self.assertEqual((self.dest/self.two.name).read_text(), 'second')
        self.assertFalse(self.one.exists())
        self.assertIn('2 files', self.panel.note)
        self.assertEqual(self.view.activity[0].title, 'Move files')
        self.assertNotIn(self.one.name, str(self.view.activity))
        self.assertFalse(self.view.activity[0].receipts)

    def test_file_actions_match_selection_and_format(self):
        (self.root/'Zip archive.zip').touch()
        self.key('f', 'x', 'x')
        self.assertEqual({row.path for row in self.panel.selected}, {self.one})
        self.assertIsNone(self.key(' '))
        self.assertIn('No preview', self.panel.note)
        self.assertNotIn('Quick Look', self.draw())
        self.key(curses.KEY_HOME, curses.KEY_SF)
        self.assertEqual({row.path for row in self.panel.selected}, {self.one})

    def test_filter_location_and_resize(self):
        self.key('/')
        self.panel.paste('清')
        self.key('\n')
        self.assertEqual(self.panel.current.path, self.two)
        self.assertIn('清单', self.draw(12, 24))
        self.key('\x1b', '\x0c')
        self.panel.paste(str(self.dest))
        self.draw(12, 24)
        self.key('\n')
        self.assertEqual(self.panel.folder, self.dest)
        self.key('u', curses.KEY_END, curses.KEY_F2)
        self.draw(12, 24)
        self.key('\x15')
        self.panel.paste('い'*72 + '.md')
        self.key('\n')
        self.draw(12, 24)
        self.key(curses.KEY_END)
        self.assertIn('replaced', self.draw(12, 24))
        self.key('\n')
        self.assertTrue(self.two.exists())
        self.assertIsNone(self.panel.review)

    def test_batch_copy_cancel_then_confirm_and_no_overwrite(self):
        self.key(curses.KEY_DOWN, 'x', 'x', 'c')
        self.panel.paste('Design')
        self.key('\n')
        self.assertIn('2 files', self.draw())
        self.key('\t', '\n')
        self.assertEqual(list(self.dest.iterdir()), [])
        self.key('c')
        self.panel.paste('Design')
        self.key('\n', '\t', ' ')
        self.assertEqual((self.dest/self.one.name).read_text(), 'one')
        self.assertEqual((self.dest/self.two.name).read_text(), 'second')
        self.assertTrue(self.two.exists())
        self.key('\x01', 'm')
        self.panel.paste('Design')
        self.key('\n')
        self.assertIsNone(self.panel.review)
        self.assertIn('in use', self.panel.note)
        self.assertTrue(self.one.exists())

    def test_nonadjacent_marks_and_size_limits(self):
        for name in ('A', 'B', 'C', 'D', 'E'):
            (self.root/name).write_text(name)
        self.key('f', curses.KEY_DOWN, 'x', 'j', 'x', 'j', 'x')
        self.assertEqual({row.path.name for row in self.panel.selected}, {'A', 'C', 'E'})
        self.key('c')
        self.panel.paste('Design')
        with patch.object(ops, 'COPY_LIMIT', 2):
            self.key('\n')
            self.assertIsNone(self.panel.review)
        with patch.object(ops, 'BATCH_LIMIT', 2):
            self.key('\n')
            self.assertIsNone(self.panel.review)
        self.key('\n', '\t', ' ')
        self.assertEqual({p.name for p in self.dest.iterdir()}, {'A', 'C', 'E'})

    def test_copy_stages_incomplete_bytes_and_never_publishes_them(self):
        review = ops.prepare('Copy', self.panel.rows[1:], 'Design')
        with patch.object(ops.os, 'fsync', side_effect=OSError('disk full')):
            with self.assertRaisesRegex(ValueError, '0/2'):
                ops.apply(review)
        self.assertEqual(list(self.dest.iterdir()), [])
        self.assertTrue(self.one.exists())
        (self.dest/self.two.name).symlink_to(self.root/'absent')
        with self.assertRaisesRegex(ValueError, '0/2'):
            ops.apply(review)
        self.assertTrue((self.dest/self.two.name).is_symlink())
        self.assertFalse((self.dest/self.one.name).exists())

    def test_rename_input_validation_and_cancel(self):
        self.key(curses.KEY_DOWN, 'n')
        for name in ('../other', '/tmp/test', '.hidden', self.two.name, 'secret.key', '.', '..'):
            self.key('\x15')
            self.panel.paste(name)
            self.key('\n')
            self.assertIsNone(self.panel.review)
            self.assertTrue(self.panel.note)
        self.key('\x15')
        self.panel.paste('Updated.md')
        self.key('\n', '\x1b')
        self.assertTrue(self.one.exists())
        self.key('n', '\x15')
        self.panel.paste('Updated.md')
        self.key('\n', '\t', ' ')
        self.assertFalse(self.one.exists())
        self.assertEqual((self.root/'Updated.md').read_text(), 'one')
        self.assertEqual(self.panel.current.path.name, 'Updated.md')

    def test_recheck_before_first_change_and_partial_completion(self):
        items = self.panel.rows[1:]
        review = ops.prepare('Move', items, 'Design')
        collision = self.dest/self.two.name
        collision.write_text('other')
        with self.assertRaisesRegex(ValueError, '0/2'):
            ops.apply(review)
        self.assertTrue(self.one.exists())
        self.assertEqual(collision.read_text(), 'other')
        collision.unlink()
        self.two.write_text('new')
        with self.assertRaisesRegex(ValueError, '0/2'):
            ops.apply(review)
        self.assertTrue(self.one.exists())
        self.key('f')
        review = ops.prepare('Move', self.panel.rows[1:], 'Design')
        rename = ops._rename
        def race(*args):
            if args[1] == self.two.name:
                collision.write_text('winner')
            rename(*args)
        with patch.object(ops, '_rename', side_effect=race), self.assertRaisesRegex(ValueError, '1/2'):
            ops.apply(review)
        self.assertEqual(collision.read_text(), 'winner')
        self.assertEqual(self.two.read_text(), 'new')
        self.assertEqual((self.dest/self.one.name).read_text(), 'one')

    def test_replaced_folder_and_links_block_delivery(self):
        review = ops.prepare('Copy', self.panel.rows[1:], 'Design')
        self.dest.rename(self.root/'Original')
        self.dest.mkdir()
        with self.assertRaisesRegex(ValueError, 'Destination changed'):
            ops.apply(review)
        self.dest.rmdir()
        self.dest.symlink_to(self.root/'Original')
        with self.assertRaises(ValueError):
            ops.apply(review)
        self.assertEqual(list(self.dest.iterdir()), [])
        self.root.rename(self.home/'Old')
        self.root.symlink_to(self.home/'Old')
        with self.assertRaises(ValueError):
            ops.listing(self.root)
        self.key(curses.KEY_DOWN, 't')
        self.assertIsNone(self.panel.review)
        self.assertTrue(self.one.exists())

    def test_recoverable_trash_and_orphaned_name(self):
        self.key(curses.KEY_DOWN, curses.KEY_DC)
        self.assertFalse(self.trash.exists())
        self.key('\n')
        self.assertTrue(self.one.exists())
        self.trash.mkdir(mode=0o700, parents=True)
        files = self.trash/'files'
        files.mkdir(mode=0o700)
        (files/self.one.name).write_text('keep')
        self.key('\x01', 't', '\t', ' ')
        self.assertFalse(self.one.exists(), self.panel.note)
        self.assertFalse(self.two.exists())
        self.assertEqual((files/self.one.name).read_text(), 'keep')
        self.assertEqual((files/('1.'+self.one.name)).read_text(), 'one')
        record = self.trash/'info'/('1.'+self.one.name+'.trashinfo')
        self.assertIn('Path='+quote(str(self.one)), record.read_text())
        self.assertIn('DeletionDate=', record.read_text())

    def test_unavailable_trash_never_permanently_deletes(self):
        self.key(curses.KEY_END, 't')
        self.trash.parent.mkdir(parents=True)
        self.trash.symlink_to(self.dest)
        self.key('\t', ' ')
        self.assertEqual(self.two.read_text(), 'second')
        self.assertEqual(list(self.dest.iterdir()), [])
        self.assertIn('0/1', self.panel.note)

    def test_replaced_trash_destination_cancels_batch(self):
        self.trash.mkdir(mode=0o700, parents=True)
        self.key(curses.KEY_DOWN, 't')
        self.trash.rename(self.trash.with_name('previous'))
        self.trash.mkdir(mode=0o700)
        self.key('\t', ' ')
        self.assertIn('Trash changed', self.panel.note)
        self.assertTrue(self.one.exists())
        self.assertEqual(list(self.trash.iterdir()), [])

    def test_privacy_change_revokes_review_menu_and_listing(self):
        self.key(curses.KEY_DOWN, 't', '\t')
        self.view.private_desktop.return_value = False
        self.key(' ')
        self.assertTrue(self.one.exists())
        self.assertIsNone(self.panel.review)
        self.assertNotIn('June', self.draw())
        self.assertEqual(self.panel.rows, [])
        self.view.private_desktop.return_value = True
        self.panel.refresh()
        self.key('\t')
        self.assertIn('Actions', self.draw())
        with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='test'):
            self.panel.refresh()
            self.assertIsNone(self.panel.menu)
            self.assertIn('hidden', self.draw())

    def test_dual_panes_breadcrumbs_resize_and_move(self):
        self.key('p', curses.KEY_DOWN, 'x')
        text = self.draw()
        self.assertIn('F6 Switch', text)
        self.assertIn('Design', text)
        self.key(curses.KEY_F6)
        self.assertEqual(self.panel.folder, self.dest)
        self.assertIn('Right', self.draw(12, 24))
        self.key(']')
        self.assertEqual(self.panel._items()[0].path, self.one)
        self.key('M')
        self.assertIn(str(self.dest), self.draw())
        self.key('\n')
        self.assertTrue(self.one.exists())
        self.key('M', '\t', ' ')
        self.assertEqual((self.dest/self.one.name).read_text(), 'one')
        self.draw()
        self.mouse(55, 4)
        self.assertEqual(self.panel.current.path, self.dest/self.one.name)
        self.draw()
        self.mouse(57, 2)
        self.assertEqual(self.panel.folder, self.root)
        self.key('p', 'z')
        self.assertIn('Undo', self.draw())
        self.key('\t', ' ')
        self.assertEqual(self.one.read_text(), 'one')
        self.key('Z', '\t', ' ')
        self.assertTrue((self.dest/self.one.name).exists())

    def test_batch_rename_preview_undo_and_stale_redo(self):
        self.key('\x01', 'n', '\x15')
        self.panel.paste('Brief {n} {name}{ext}')
        self.key('\n')
        self.assertIn('清单.txt  →  Brief 02 清单.txt', self.draw())
        self.assertTrue(self.two.exists())
        self.key('\t', ' ')
        self.assertEqual((self.root/'Brief 02 清单.txt').read_text(), 'second')
        self.key('\x1a', '\t', ' ')
        self.assertEqual(self.one.read_text(), 'one')
        self.two.write_text('new content')
        self.key('Z')
        self.assertIsNone(self.panel.review)
        self.assertTrue(self.one.exists())
        self.assertEqual(self.two.read_text(), 'new content')

    def test_review_conflicts_mixed_choices_and_late_change(self):
        for path in (self.one, self.two):
            (self.dest/path.name).write_text('keep')
        self.key('p', '\x01', 'C')
        self.assertIn('2 of 2 names in use', self.draw())
        self.assertIn('Keep Both', self.draw(12, 24))
        self.key('e', 's', curses.KEY_LEFT, 'k', 's')
        self.assertIn('Skip  清单.txt', self.draw())
        copy = self.dest/"June's notes (2).md"
        self.assertFalse(copy.exists())
        (self.dest/self.one.name).write_text('replaced')
        self.key('\t', ' ')
        self.assertIn('0/1', self.panel.note)
        self.assertFalse(copy.exists())
        self.key('\x01', 'C', 'e', 'k', 's', '\t', ' ')
        self.assertEqual(copy.read_text(), 'one')
        self.assertIn('1 skipped', self.panel.note)
        self.assertEqual((self.dest/self.one.name).read_text(), 'replaced')
        self.assertEqual((self.dest/self.two.name).read_text(), 'keep')
        self.key('z', '\t', ' ')
        self.assertFalse(copy.exists())
        self.assertTrue(self.one.exists())
        self.key('Z', '\t', ' ')
        self.assertEqual(copy.read_text(), 'one')

    def test_same_time_size_default_skip_and_click_keep_both(self):
        copy = self.dest/self.two.name
        copy.write_text('second')
        os.utime(copy, ns=(self.two.stat().st_atime_ns, self.two.stat().st_mtime_ns))
        self.key('p', curses.KEY_END, 'C')
        self.assertIn('Same size and date', self.draw())
        self.key('\n')
        self.assertIn('skipped', self.panel.note)
        self.key('C')
        self.draw()
        self.mouse(4, 22)
        self.assertIn('清单 (2).txt', self.draw())
        self.key('\t', ' ')
        self.assertEqual((self.dest/'清单 (2).txt').read_text(), 'second')

    def test_undo_only_completed_files_and_never_revert_later_edits(self):
        self.key('p', '\x01', 'M')
        move = ops._rename
        def interrupt(*args):
            if args[1] == self.two.name:
                raise OSError('interrupted')
            move(*args)
        with patch.object(ops, '_rename', side_effect=interrupt):
            self.key('\t', ' ')
        self.assertIn('1/2', self.panel.note)
        self.key('z')
        self.assertEqual(len(self.panel.review.items), 1)
        self.key('\t', ' ')
        self.assertEqual(self.one.read_text(), 'one')
        self.assertEqual(self.two.read_text(), 'second')
        self.key('\x01', 'C', '\t', ' ')
        (self.dest/self.one.name).write_text('later edit')
        self.key('z')
        self.assertIsNone(self.panel.review)
        self.assertEqual((self.dest/self.one.name).read_text(), 'later edit')
        self.assertEqual((self.dest/self.two.name).read_text(), 'second')

    def test_trash_restore_across_sessions_and_changed_record(self):
        self.key('\x01', 't', '\t', ' ')
        self.panel = Explorer(self.view, [])
        self.key('T')
        self.assertIn('清单.txt', self.draw())
        self.key('\x01', 'R')
        self.draw(12, 24)
        record = self.trash/'info'/(self.two.name+'.trashinfo')
        data = record.read_text()
        record.write_text(data.replace('Path=', 'Path=/tmp'))
        self.key('\t', ' ')
        self.assertIn('0/2', self.panel.note)
        self.assertFalse(self.one.exists())
        record.write_text(data)
        self.one.write_text('newer')
        self.key('f', '\x01', 'R', 'k', '\t', ' ')
        self.assertEqual(self.one.read_text(), 'newer')
        self.assertEqual((self.root/"June's notes (2).md").read_text(), 'one')
        self.assertEqual(self.two.read_text(), 'second')
        self.assertFalse(record.exists())
        self.assertFalse(self.panel.rows)
        self.key('\x1b')
        self.assertEqual(self.panel.folder, self.root)

    def test_trash_rejects_links_fifos_and_private_records_restore_elsewhere(self):
        self.key(curses.KEY_END, 't', '\t', ' ')
        info = self.trash/'info'
        files = self.trash/'files'
        record = info/(self.two.name+'.trashinfo')
        for name in ('private', 'link', 'fifo'):
            (files/name).touch()
        (info/'link.trashinfo').symlink_to(record)
        os.mkfifo(info/'fifo.trashinfo')
        (info/'private.trashinfo').write_text(record.read_text().replace('Path=', 'Path=/tmp/.hidden'))
        self.key('T')
        self.assertEqual(len(self.panel.rows), 1)
        self.key('m')
        self.panel.paste(str(self.dest))
        self.key('\n', '\t', ' ')
        self.assertEqual((self.dest/self.two.name).read_text(), 'second')
        self.assertFalse(record.exists())
        self.assertTrue((files/'private').exists())

    def test_prepare_move_new_subfolder_has_no_review_side_effects(self):
        for name in ('', '..', 'A/B', 'Design', '.private', 'secret', '/tmp'):
            with self.assertRaises(ValueError):
                ops.prepare_move(self.panel.rows[1:], name)
        review = ops.prepare_move(tuple(self.panel.rows[1:]), 'Website')
        self.assertEqual(review.destination, self.root/'Website')
        self.assertFalse(review.destination.exists())
        review.destination.symlink_to(self.dest)
        with self.assertRaisesRegex(ValueError, '0/2'):
            ops.apply(review)
        self.assertEqual(list(self.dest.iterdir()), [])
        review.destination.unlink()
        completed = []
        self.assertEqual(ops.apply(review, completed), 2)
        self.assertEqual(completed, ops.listing(review.destination)[0])

    def test_compare_and_duplicates_are_bounded_and_private(self):
        self.key('\x01', '=')
        self.assertIn('Different contents', self.draw())
        self.assertIn('+second', self.draw())
        self.draw(12, 24)
        self.key('\x1b')
        self.two.write_text('one')
        self.key('f', '\x01', '=')
        self.assertIn('Identical contents', self.draw())
        self.key('\x1b', 'd')
        self.assertIn('Group 1', self.draw())
        self.key('\x1b')
        with patch('console_explorer_compare.COPY_LIMIT', 1):
            self.key('d')
            self.assertIn('Partial', self.draw())
        self.key('\x1b')
        self.two.write_text('private\x1b[31m')
        self.key('f', '\x01', '=')
        self.assertNotIn('private', self.draw())
        self.view.private_desktop.return_value = False
        self.panel.refresh()
        self.assertIsNone(self.panel.report)
        self.assertIsNone(self.panel.other)
        self.assertFalse(self.panel.history)
        self.assertNotIn('June', self.draw())

    def test_archive_actions_delegate_lazily(self):
        panel = SimpleNamespace(open_panel=Mock())
        with patch.dict(sys.modules, console_archives=panel):
            self.key(curses.KEY_DOWN, 'a')
            panel.open_panel.assert_called_once_with(self.view, self.panel, 'browse')
            self.key('\x01', 'A')
            panel.open_panel.assert_called_with(self.view, self.panel, 'compress')

    def test_consecutive_undo_and_redo_across_same_inode(self):
        self.key(curses.KEY_DOWN)
        for name in ('First.md', 'Second.md'):
            self.key('n', '\x15')
            self.panel.paste(name)
            self.key('\n', '\t', ' ')
            self.assertEqual((self.root/name).read_text(), 'one')
        for key, name in [('z', 'First.md'), ('z', self.one.name), ('Z', 'First.md'), ('Z', 'Second.md')]:
            self.key(key, '\t', ' ')
            self.assertEqual(self.panel.current.path, self.root/name, self.panel.note)
            self.assertEqual((self.root/name).read_text(), 'one')

    def test_new_subfolder_stale_sources_never_create_directory(self):
        review = ops.prepare_move(self.panel.rows[1:], 'Later')
        self.two.write_text('changed after review')
        with self.assertRaisesRegex(ValueError, '0/2'):
            ops.apply(review)
        self.assertFalse(review.destination.exists())
        self.assertTrue(self.one.exists())

    def test_private_access_revokes_inactive_pane_trash_history_and_collision(self):
        self.key('p', '\x01', 'C', '\t', ' ', '\x01', 'C', 'e')
        self.assertIsNotNone(self.panel.conflict)
        self.assertTrue(self.panel.history)
        self.view.private_desktop.return_value = False
        self.panel.refresh()
        self.assertIsNone(self.panel.conflict)
        self.assertIsNone(self.panel.other)
        self.assertFalse(self.panel.history)
        self.assertFalse(self.panel.regions)
        self.assertFalse(self.panel.targets)
        self.assertFalse(self.panel.buttons)
        self.assertNotIn('June', self.draw())
        self.view.private_desktop.return_value = True
        self.panel.refresh()
        self.key('T')
        self.assertIsNotNone(self.panel.saved)
        self.view.private_desktop.return_value = False
        self.panel.refresh()
        self.assertIsNone(self.panel.saved)

    def test_compare_across_panes_scoped_duplicates_and_unsupported_targets(self):
        (self.dest/'copy.md').write_text('one')
        self.key('f')
        self.key('p', curses.KEY_DOWN, '=')
        self.assertIn('Identical contents', self.draw())
        self.key('\x1b', 'd')
        self.assertIn('No duplicate', self.draw())
        self.key('\x1b', curses.KEY_HOME, curses.KEY_RIGHT, 'd')
        self.assertIn('Group 1', self.draw())
        self.key('\x1b')
        self.one.unlink()
        self.one.symlink_to(self.dest/'copy.md')
        self.key('d')
        self.assertIn('Partial', self.draw())

    def test_keyboard_parent_folders_and_replaced_pane(self):
        self.key('p', curses.KEY_END)
        self.dest.rename(self.root/'Old')
        self.dest.mkdir()
        self.key('M')
        self.assertIn('folder changed', self.panel.note)
        self.assertIsNone(self.panel.review)
        self.assertTrue(self.two.exists())
        self.key(']', 'f', 'b')
        self.assertIn('Parent folders', self.draw())
        self.key('\n')
        self.assertEqual(self.panel.folder, self.root)
        self.assertEqual(self.panel.current.path, self.dest)

    def test_transfer_preserves_other_pane_filter_and_marks(self):
        (self.dest/'Draft.txt').write_text('draft')
        self.key('f', 'p', ']', '/', 'D', '\n', 'x', ']', curses.KEY_END, 'C', '\t', ' ', ']')
        self.assertEqual(self.panel.query, 'D')
        self.assertEqual([row.path.name for row in self.panel.rows], ['Draft.txt'])
        self.assertEqual(self.panel.selected, {self.panel.current})
        self.assertEqual((self.dest/self.two.name).read_text(), 'second')
