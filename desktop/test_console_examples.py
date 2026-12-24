# SPDX-License-Identifier: GPL-2.0-or-later
"""The examples catalog is local, searchable, and only fills an editable draft."""
import curses
import os
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_cli import execute
from console_examples import listing
from console_rich import width
from console_tui import Console


class ExamplesTests(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_CONFIG_HOME=home, XDG_STATE_HOME=home,
                                     NO_COLOR='1', LUMEN_REDUCED_MOTION='1'))
        self.enterContext(patch('console_cli.rpc', side_effect=AssertionError))
        self.fetch = self.enterContext(patch('console_tui.execute', side_effect=RuntimeError('offline')))
        self.view = Console(Mock())
        self.fetch.reset_mock()

    def open_examples(self, words=''):
        self.view.set_line(('/examples ' + words).rstrip())
        self.view.submit()
        self.assertIsNotNone(self.view.panel)
        self.assertFalse(self.view.line)

    def draw(self, h=22, w=100):
        screen = self.view.screen
        screen.getmaxyx.return_value = h, w
        screen.reset_mock()
        self.view.draw()
        cells = [' '*w for _ in range(h)]
        for call in screen.addstr.call_args_list:
            y, x, text, _ = call.args
            self.assertIn(y, range(h))
            self.assertTrue(0 <= x and x + width(text) < w)
            cells[y] = cells[y][:x] + text + cells[y][x+width(text):]
        return '\n'.join(line.strip() for line in cells)

    def test_catalog_has_local_routes(self):
        # Exercise the prompt dispatch without resolving targets, reading files or contacting a service.
        all_requests = listing([])['examples']
        self.assertEqual(len({r['request'] for r in all_requests}), len(all_requests))
        for row in all_requests:
            text = row['request']
            with self.subTest(text=text), patch.object(self.view, 'investigate') as diagnose, \
                    patch.object(self.view, 'propose') as plan, patch('console_find.Find') as find:
                self.view.panel = None
                self.view.set_line(text)
                self.view.submit()
                if row['topic'] == 'Diagnostics':
                    diagnose.assert_called_once_with(text)
                elif 'PDF' in text:
                    self.assertTrue(find.call_args.kwargs['download_day'])
                else:
                    plan.assert_called_once()
                    self.assertNotIn('?', [step[0] for step in plan.call_args.args[0]])
                self.assertIsNone(self.view.pending)
        self.fetch.assert_not_called()

    def test_search_and_draft(self):
        view = self.view
        self.open_examples('ram')
        self.assertIn("What's using all my memory?", self.draw())
        view.key('\x1b')
        self.assertFalse(view.panel.browser.query)
        for c in 'dnd 4PM':
            view.key(c)
        listing_data = execute(['examples', 'dnd', '4PM'])
        self.assertEqual(len(listing_data['examples']), 1)
        request = listing_data['examples'][0]['request']
        self.assertIn(request, listing_data['lines'][0])
        self.assertIn(request, self.draw())
        view.key('\t')
        self.assertIsNone(view.panel)
        self.assertEqual(view.line, request)
        view.key(curses.KEY_BACKSPACE)
        self.assertEqual(view.line, request[:-1])
        self.assertFalse(view.planner or view.history or view.pending)
        self.fetch.assert_not_called()

    def test_multistep_request_needs_separate_submission(self):
        view = self.view
        self.open_examples('presentation')
        with patch.object(view, 'propose') as plan:
            view.key('\n')
            self.assertIsNone(view.panel)
            self.assertIn('Mute alerts', view.line)
            plan.assert_not_called()
            view.key('\n')
            self.assertEqual(plan.call_args.args[0], [['quiet', '1h'], ['power', 'awake', '1h']])
        self.fetch.assert_not_called()

    def test_empty_results_paste_and_escape(self):
        view = self.view
        self.open_examples()
        view.screen.get_wch.side_effect = iter('[200~No match\r/exit\x1b[201~')
        self.assertTrue(view.read_paste())
        self.assertIn('No matches', self.draw(12, 24))
        self.assertFalse(listing(['nonexistent'])['examples'])
        view.key('\n')
        self.assertFalse(view.line)
        view.key('\x15')
        view.key(curses.KEY_END)
        view.key(curses.KEY_RIGHT)
        self.assertIn('Fill prompt', self.draw(12, 24))
        view.panel.paste('remove')
        view.key(curses.KEY_LEFT)
        self.assertFalse(view.panel.browser.query)
        view.key('\x1b')
        self.assertIsNone(view.panel)
        self.assertFalse(view.line or view.history)

    def test_resize_monochrome_and_full_request_preview(self):
        view = self.view
        self.open_examples()
        for h, w in ((12, 24), (16, 78), (25, 120)):
            view.key(curses.KEY_HOME)
            for item in view.panel.browser.visible:
                text = self.draw(h, w)
                self.assertIn('›', text)
                parts = (line.replace('┃', '│').split('│')[-1].strip() for line in text.splitlines())
                self.assertIn(item.id.request, ' '.join(parts))
                self.assertIsNone(view.deadline())
                view.key(curses.KEY_DOWN)
        view.key('\x02')
        self.assertLess(view.panel.adjust, 0)
        self.draw(16, 78)
        view.key('\x06')
        self.assertEqual(view.panel.adjust, 0)

    def test_pointer_navigation_and_edit(self):
        view = self.view
        self.open_examples()
        b = view.panel.browser

        def mouse(x, y, event):
            with patch('curses.getmouse', return_value=(0, x, y, 0, event)):
                view.key(curses.KEY_MOUSE)

        self.draw()
        mouse(2, 5, curses.BUTTON1_CLICKED)
        self.assertEqual(b.index, 1)
        mouse(4, 5, curses.BUTTON5_PRESSED)
        self.assertEqual(b.index, 2)
        mouse(4, 4, curses.BUTTON3_CLICKED)
        self.assertEqual(b.index, 0)
        self.assertIn('Fill prompt', self.draw())
        view.key('\x1b')
        self.draw()
        mouse(*max(b.track, key=b.track.get), curses.BUTTON1_DOUBLE_CLICKED)
        self.assertEqual(b.index, len(b.visible)-1)
        self.draw()
        mouse(85, 4, curses.BUTTON1_DOUBLE_CLICKED)
        self.assertFalse(view.line)
        selected = b.selected.request
        mouse(4, max(b.cells), curses.BUTTON1_DOUBLE_CLICKED)
        self.assertEqual(view.line, selected)
        self.assertFalse(view.panel or view.planner or view.pending)
        self.fetch.assert_not_called()
