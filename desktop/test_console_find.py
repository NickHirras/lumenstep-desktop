# SPDX-License-Identifier: GPL-2.0-or-later
"""Disposable file names, workflows and a synthetic desktop connection."""
import curses
import os
from pathlib import Path
import shlex
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from console_art import Palette
import console_cli
from console_find import Find
from console_lists import Command
from console_rich import width
import console_workflows as workflows


class FindTests(unittest.TestCase):
    def setUp(self):
        root = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=root, XDG_CONFIG_HOME=root, XDG_STATE_HOME=root,
                                     LUMEN_MCP_SESSION_TOKEN='', NO_COLOR='1'))
        self.root = Path(root)
        self.view = SimpleNamespace(project_root=self.root, palette=Palette('mono'), screen=Mock())
        self.file = self.root/'Documents'/"Design team's notes.md"
        self.file.parent.mkdir()
        self.file.write_text('Never read this')
        workflows.save('Design review', [['open', 'Private workflow step']])
        self.data = {
            'status': dict(sharing=False),
            'windows': dict(windows=[dict(id=9, app='Editor', title='Design 指南', workspace=2)]),
            'apps': dict(apps=[dict(id="Studio's.desktop", name='Designer')]),
            'settings': dict(pages=['design', 'sound'], settings={'password': 'Private value'}),
            '_chat': dict(threads=[dict(id='t-01234567', title='Design chat', text='Private message')]),
        }
        self.rpc = self.enterContext(patch('console_cli.rpc', side_effect=lambda argv: self.data[argv[0]]))

    def draw(self, panel, h=25, w=80):
        lines = []
        def put(y, x, value, style='text'):
            self.assertIn(y, range(h))
            self.assertGreaterEqual(x, 0)
            self.assertLess(x + width(value), w)
            lines.append(value)
        panel.draw(self.view, put, h, w)
        return '\n'.join(lines)

    def test_grouped_actions_are_bound_to_ids_and_use_interactive_review(self):
        with patch('builtins.open', side_effect=AssertionError), patch('console_workflows.load', side_effect=AssertionError):
            panel = Find(self.view, ['DeSiGn'])
            rendered = self.draw(panel)
        for group in ('WINDOWS', 'FILES', 'APPLICATIONS', 'SETTINGS', 'CONVERSATIONS', 'WORKFLOWS'):
            self.assertIn(group, rendered)
        self.assertNotIn('Private', rendered)
        self.assertNotIn('DeSiGn', str(self.rpc.call_args_list))
        for argv in [('windows', 'focus', '@9'), ('files', str(self.file)), ('open', "@Studio's.desktop"),
                     ('settings', 'open', 'design'), ('chat', 't-01234567'), ('run', 'Design review')]:
            self.assertEqual(panel.key(self.view, '\t'), ('run', Command(argv, draft=True)))
            result = panel.key(self.view, '\n')
            self.assertEqual(result, ('run', Command(argv)))
            self.assertEqual(shlex.split(result[1].line[1:]), list(argv))
            panel.key(self.view, curses.KEY_DOWN)
        with patch('console_workflows.apply', side_effect=AssertionError):
            self.assertEqual(console_cli.execute(list(argv), interactive=True)['steps'],
                             [['open', 'Private workflow step']])

    def test_keyboard_mouse_and_stale_menu(self):
        self.data['apps']['apps'].append(dict(id='second.desktop', name='Designer'))
        panel = Find(self.view, ['designer'])
        self.draw(panel, 12, 24)
        first, second = panel.browser.cells
        def mouse(y, event):
            with patch('curses.getmouse', return_value=(0, 4, y, 0, event)):
                return panel.key(self.view, curses.KEY_MOUSE)
        self.assertIsNone(mouse(second, curses.BUTTON1_CLICKED))
        self.assertEqual(panel.browser.index, 1)
        mouse(first, curses.BUTTON4_PRESSED)
        self.assertEqual(panel.browser.index, 0)
        self.assertEqual(mouse(second, curses.BUTTON1_DOUBLE_CLICKED),
                         ('run', Command(('open', '@second.desktop'))))
        panel.key(self.view, curses.KEY_RIGHT)
        self.assertIn('Edit command', self.draw(panel, 12, 24))
        self.assertIsNone(panel.key(self.view, curses.KEY_RIGHT))
        self.data['apps']['apps'].reverse()
        panel.refresh()
        self.assertEqual(panel.browser.index, 0)
        panel.key(self.view, curses.KEY_DOWN)
        self.assertEqual(panel.key(self.view, '\n'), ('run', Command(('open', '@second.desktop'), True)))
        self.data['apps']['apps'].pop(0)
        self.assertIsNone(panel.key(self.view, '\n'))
        self.assertFalse(panel.browser.stack)
        self.assertEqual(panel.browser.index, -1)
        self.assertIsNone(panel.key(self.view, '\n'))
        self.assertEqual(panel.key(self.view, '\x1b'), 'back')

    def test_filter_paste_and_back(self):
        panel = Find(self.view, [])
        for key in '指南':
            panel.key(self.view, key)
        self.assertIn('指南', self.draw(panel, 12, 24))
        panel.key(self.view, curses.KEY_RIGHT)
        panel.paste('ignored\n')
        self.assertIsNone(panel.key(self.view, '\x1b'))
        self.assertEqual(panel.browser.query, '指南')
        panel.key(self.view, '\x15')
        panel.paste('t-01234567')
        self.assertEqual(panel.browser.selected, ('chat', 't-01234567'))
        panel.paste('x'*150)
        self.assertEqual(len(panel.browser.query), 128)
        self.assertIn('No matches', self.draw(panel, 12, 24))
        self.assertEqual(panel.key(self.view, curses.KEY_LEFT), 'back')
        panel.close()
        self.assertIsNone(panel.next_tick)
        self.assertFalse(panel.browser.visible)

    def test_bounded_scan_and_compact_navigation_across_sections(self):
        downloads = self.root/'Downloads'
        downloads.mkdir()
        for i in range(270):
            (downloads/f'File {i}').touch()
        panel = Find(self.view, [])
        self.assertEqual(sum(row.detail == 'Downloads' for row in panel.browser.visible), 256)
        self.rpc.reset_mock()
        panel.paste('design')
        for i in range(6):
            self.draw(panel, 12, 24)
            self.assertIn(i, panel.browser.cells.values())
            panel.key(self.view, curses.KEY_DOWN)
        self.rpc.assert_not_called()
        panel.key(self.view, curses.KEY_RIGHT)
        panel.key(self.view, curses.KEY_DOWN)
        self.assertEqual(panel.key(self.view, '\n'), ('run', Command(('workflow', 'show', 'Design review'))))

    def test_sharing_lock_loss_of_connection_and_recovery(self):
        panel = Find(self.view, ['指南'])
        panel.key(self.view, curses.KEY_RIGHT)
        self.draw(panel)
        self.data['status'].update(sharing=True, presentation=['titles', 'dashboards'])
        self.assertIsNone(panel.key(self.view, '\n'))
        self.assertIn('Hidden while sharing', self.draw(panel))
        self.assertFalse(panel.browser.stack or panel.browser.query or panel.browser.cells)
        self.assertFalse(panel.browser.spec.rows)
        with patch('os.scandir', side_effect=AssertionError):
            for state in ({}, dict(sharing=False, locked=True), dict(sharing=0), dict(sharing=False, redacted=True)):
                self.data['status'] = state
                panel.refresh()
                self.assertTrue(panel.hidden)
            with patch('console_cli.rpc', side_effect=RuntimeError('Private error')):
                panel.refresh()
                self.assertNotIn('Private', self.draw(panel))
            with patch.dict(os.environ, LUMEN_MCP_SESSION_TOKEN='active'):
                self.data['status'] = dict(sharing=False)
                panel.refresh()
                self.assertTrue(panel.hidden)
        self.data['_chat']['redacted'] = True
        panel.refresh()
        self.assertFalse(panel.browser.visible)
        self.data['_chat']['redacted'] = False
        panel.refresh()
        self.assertTrue(panel.browser.visible)
        self.assertFalse(panel.browser.query)
        self.data['status']['sharing'] = True
        panel.refresh()
        self.assertNotIn('Design', self.draw(panel))

    def test_partial_results_redaction_and_no_symlinks(self):
        del self.data['apps']
        self.data['windows']['windows'][0]['title'] = 'Design password=secret-value'
        self.data['_chat']['threads'][0]['title'] = 'Design token=secret-value'
        (self.root/'Downloads').symlink_to(self.file.parent)
        (self.root/'Design alias').symlink_to(self.file)
        (self.root/'.Design hidden').touch()
        (self.root/'Design token=secret-value').touch()
        os.mkfifo(self.root/'Design pipe')
        panel = Find(self.view, ['design'])
        self.assertIn('Unavailable', self.draw(panel))
        self.assertNotIn('secret-value', repr(panel.browser.visible))
        self.assertEqual([r.id for r in panel.browser.visible if r.id[0] == 'files'], [('files', str(self.file))])
        panel.key(self.view, curses.KEY_DOWN)
        self.file.unlink()
        self.file.symlink_to(self.root/'Design pipe')
        self.assertIsNone(panel.key(self.view, '\t'))
        self.assertIsNone(panel.browser.selected)


if __name__ == '__main__':
    unittest.main()
