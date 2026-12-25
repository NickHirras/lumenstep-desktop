# SPDX-License-Identifier: GPL-2.0-or-later
"""Conversational file review with sample screenshots only."""
from dataclasses import replace
from datetime import date, datetime, timedelta
import os
import sys
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from test_console_archives import Fixture
import console_explorer_ops as ops
import console_file_requests as requests

_FIND = 'Find screenshots from last week'
_MOVE = 'Move them into a new folder called Website'
_COMPRESS = 'Compress that folder'


class Requests(Fixture):
    def setUp(self):
        super().setUp()
        self.pics = self.root/'Pictures'
        self.pics.mkdir()
        self.dest = self.pics/'Website'
        today = date.today()
        self.monday = today - timedelta(days=today.weekday()+7)
        self.one = self.sample('Screenshot 1.png', 0)
        self.two = self.sample('Screen shot 2.jpeg', 6)
        self.sample('Screenshot 3.jpg', -1)
        self.sample('Screenshot 4.png', 7)
        self.sample('Screenshot private password.png', 1)
        self.sample('Other.png', 3)
        (self.pics/'Screenshot link.png').symlink_to(self.one)

    def sample(self, name, day):
        path = self.pics/name
        path.write_text('sample')
        stamp = datetime.combine(self.monday+timedelta(days=day), datetime.min.time()).timestamp()
        os.utime(path, (stamp, stamp))
        return path

    def route(self, text):
        self.assertTrue(requests.route(self.view, text))

    def find(self):
        self.route(_FIND)
        self.key('\x1b')

    def move(self):
        self.find()
        self.route(_MOVE)
        self.key('\t', ' ')

    def test_find_move_compress_and_single_use(self):
        self.route(_FIND)
        self.assertIn('2 selected', self.draw())
        self.assertEqual({i.path for i in self.view.file_context.items}, {self.one, self.two})
        self.key('\x1b')
        self.route(_MOVE)
        self.assertIn('Website', self.draw(24, 90))
        self.assertFalse(self.dest.exists())
        self.key('\t', ' ')
        self.assertEqual({p.name for p in self.dest.iterdir()}, {self.one.name, self.two.name})
        self.route(_COMPRESS)
        self.assertIn('Compress ZIP', self.draw())
        output = self.pics/'Website.zip'
        self.assertFalse(output.exists())
        self.key('\t', ' ')
        with zipfile.ZipFile(output) as archive:
            self.assertEqual(set(archive.namelist()), {'Website/', 'Website/'+self.one.name, 'Website/'+self.two.name})
        self.assertIsNone(self.view.file_context)
        with self.assertRaises(ValueError):
            self.route(_COMPRESS)
        self.assertNotIn('Website', str(self.view.append.call_args_list))

    def test_toggle_only_moves_original_choice_even_if_new_match_appears(self):
        self.route(_FIND)
        excluded = self.view.file_context.items[0].path
        self.key('\n', '\x1b')
        new = self.sample('Screenshot 0.png', 2)
        self.route(_MOVE)
        self.key('\t', ' ')
        self.assertTrue(excluded.exists())
        self.assertTrue(new.exists())
        self.assertEqual(len(list(self.dest.iterdir())), 1)

    def test_direct_compression_and_revoked_review(self):
        self.find()
        self.route('Compress them')
        self.view.file_context = None
        self.key('\t', ' ')
        self.assertFalse((self.pics/'Archive.zip').exists())
        self.find()
        self.route('Compress them')
        self.key('\t', ' ')
        with zipfile.ZipFile(self.pics/'Archive.zip') as archive:
            self.assertEqual(set(archive.namelist()), {self.one.name, self.two.name})
        self.assertTrue(self.one.exists())
        self.assertTrue(self.two.exists())

    def test_enter_and_escape_cancel_without_creating_folder(self):
        self.find()
        for key in ('\n', '\x1b'):
            self.route(_MOVE)
            self.key('\t', key)
            self.assertFalse(self.dest.exists())
            self.assertTrue(self.one.exists())
        with self.assertRaises(ValueError):
            self.route(_COMPRESS)

    def test_replace_during_search_or_review_never_moves_anything(self):
        for during_review in (False, True):
            self.find()
            if during_review:
                self.route(_MOVE)
            self.two.unlink()
            self.sample(self.two.name, 6)
            if during_review:
                self.key('\t', ' ')
            else:
                with self.assertRaises(ValueError):
                    self.route(_MOVE)
            self.assertTrue(self.one.exists())
            self.assertFalse(self.dest.exists())
            self.assertIsNone(self.view.file_context)

    def test_late_conflict_and_partial_move_clear_context(self):
        self.find()
        self.route(_MOVE)
        self.dest.mkdir()
        self.key('\t', ' ')
        self.assertFalse(list(self.dest.iterdir()))
        self.dest.rmdir()
        rename = ops._rename
        def fail_second(source, name, dest, target):
            if name == self.one.name:
                raise ValueError('Stopped')
            rename(source, name, dest, target)
        with patch.object(ops, '_rename', fail_second):
            self.move()
        self.assertIn('1/2 complete', str(self.view.append.call_args))
        self.assertIsNone(self.view.file_context)
        self.assertTrue(self.one.exists())
        self.assertTrue((self.dest/self.two.name).exists())

    def test_new_or_changed_folder_contents_never_join_the_batch(self):
        self.move()
        (self.dest/'extra').touch()
        with self.assertRaises(ValueError):
            self.route(_COMPRESS)
        self.assertIsNone(self.view.file_context)
        self.assertFalse((self.pics/'Website.zip').exists())

    def test_review_rechecks_files_and_expiry(self):
        self.move()
        self.route(_COMPRESS)
        (self.dest/self.two.name).write_text('change')
        self.key('\t', ' ')
        self.assertFalse((self.pics/'Website.zip').exists())
        self.sample(self.one.name, 0)
        self.find()
        self.view.file_context = replace(self.view.file_context, expires=0)
        with self.assertRaises(ValueError):
            self.route(_MOVE)
        self.find()
        self.route(_MOVE+'2')
        self.view.panel.expires = 0
        self.key('\t', ' ')
        self.assertFalse((self.pics/'Website2').exists())

    def test_no_private_or_ambiguous_targets(self):
        for name in ('..', '.ssh', 'token', '/elsewhere', 'a/b', 'one\\two'):
            self.find()
            with self.assertRaises(ValueError):
                self.route(_MOVE.replace('Website', name))
        self.find()
        self.route(_MOVE)
        self.view.private_desktop.return_value = False
        self.key('\t', ' ')
        self.assertFalse(self.dest.exists())
        self.assertIsNone(self.view.file_context)
        with self.assertRaises(ValueError):
            self.route(_FIND)
        self.view.private_desktop.return_value = True
        with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='dummy'), self.assertRaises(ValueError):
            self.route(_FIND)
        self.view.record = True
        with self.assertRaises(ValueError):
            self.route(_FIND)
        for request in ('/find screenshots', 'Open the second one', 'Move the window', 'Compress my home'):
            self.assertFalse(requests.route(self.view, request))


if __name__ == '__main__':
    unittest.main()
