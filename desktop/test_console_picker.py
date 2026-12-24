# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise both pickers from the main prompt and an unsent attachment."""
import curses
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_tui
from console_rich import width


class PickerTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.root), XDG_CONFIG_HOME=str(self.root),
                                     XDG_STATE_HOME=str(self.root), NO_COLOR='1', clear=True))
        self.fetch = self.enterContext(patch('console_tui.execute', side_effect=RuntimeError('offline')))
        self.view = console_tui.Console(Mock())
        self.screen = self.view.screen

    def draw(self, h=24, w=100):
        self.screen.getmaxyx.return_value = h, w
        self.screen.reset_mock()
        self.view.draw()
        for call in self.screen.addstr.call_args_list:
            y, x, text, _ = call.args
            self.assertLess(x + width(text), w)
            self.assertTrue(0 <= y < h)
        return ' '.join(c.args[2] for c in self.screen.addstr.call_args_list)

    def test_fuzzy_search_resize_and_cancel(self):
        view = self.view
        view.set_line('/sta')
        view.pos = 2
        view.key('\x10')
        for char in 'hlth':
            view.key(char)
        self.assertIn('/health save Morning', self.draw())
        initial = view.picker.edge
        view.key('\x06')
        self.draw()
        self.assertGreater(view.picker.edge, initial)
        self.assertIn('/health', self.draw(12, 24))
        self.assertIsNone(view.deadline())
        view.key('\x1b')
        self.assertEqual((view.line, view.pos), ('/sta', 2))
        self.fetch.assert_called_once_with(['status'])

    def test_paste_and_mouse_do_not_dispatch(self):
        view = self.view
        view.key('\x10')
        self.screen.get_wch.side_effect = iter('[200~quiet\r\x1b[201~')
        self.assertTrue(view.read_paste())
        self.assertIsNotNone(view.picker)
        view.key('\x15')
        view.picker.paste('quiet')
        self.draw()
        with patch('curses.getmouse', return_value=(0, 4, 4, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            view.key(curses.KEY_MOUSE)
        self.assertEqual(view.line, '/quiet ')
        self.assertIsNone(view.picker)
        self.fetch.assert_called_once_with(['status'])
        view.pending = ('Review', Mock())
        for key in ('\x10', '\x0f'):
            view.key(key)
        self.assertIsNone(view.picker)
        view.pending[1].assert_not_called()

    def test_browse_does_not_read_or_open_files(self):
        view = self.view
        folder = self.root/'My Studio'
        folder.mkdir()
        file = folder/"June's notes.md"
        file.touch()
        (folder/'ignored').symlink_to(file)
        (folder/'.env').touch()
        view.key('\x0f')
        view.key('\r')
        self.assertEqual(view.picker.items, [(file.name, 'File')])
        view.key(curses.KEY_LEFT)
        self.assertEqual(view.picker.folder, self.root)
        view.key('\n')
        view.key('\n')
        self.assertEqual(console_tui.parse(view.line), ['files', str(file)])
        view.key('\x0f')
        view.key('\r')
        view.key('\x0f')
        self.assertEqual(console_tui.parse(view.line), ['files', str(folder)])
        (folder/'.git').mkdir()
        view.key('\x0f')
        view.key('\r')
        view.key('\x0f')
        self.assertEqual(console_tui.parse(view.line), ['project', str(folder)])
        self.fetch.assert_called_once_with(['status'])

    def test_attachment_path_needs_separate_review(self):
        view = self.view
        (self.root/'sample.txt').touch()
        (self.root/'ignored.bin').touch()
        view.chat = Mock(path_draft=('Draft', 5), review=None)
        with patch('console_attachments.review') as review:
            view.key('\x0f')
            self.assertIn('sample.txt', self.draw())
            self.assertEqual(len(view.picker.items), 1)
            view.key('\n')
            self.assertEqual(view.line, str(self.root/'sample.txt'))
            review.assert_not_called()
            view.key('\x1b')
            self.assertEqual(view.line, 'Draft')

    def desktop(self):
        self.view.project_root = self.root
        self.view.completion_privacy({'sharing': False})
        self.data = {
            'status': dict(sharing=False, personal=True),
            'windows': dict(windows=[dict(id=8, app='Editor', title='Design notes', focused=True)]),
            'apps': dict(apps=[dict(id="Ada's Studio.desktop", name='Designer'),
                               dict(id='second.desktop', name='Designer')]),
        }
        self.rpc = self.enterContext(patch('console_cli.rpc', side_effect=lambda args: self.data[args[0]]))
        self.file = self.root / "Design team's brief.md"
        self.file.write_text('Do not read me.')
        (self.root / 'Design link').symlink_to(self.file)
        (self.root / 'Design.key').touch()
        (self.root / '.Design').touch()

    def palette(self, text=''):
        self.view.key('\x10')
        self.view.picker.paste(text)
        return self.view.picker

    def test_mixed_results_stay_local_and_files_fill_a_quoted_draft(self):
        self.desktop()
        (self.root / 'Editor draft.txt').touch()
        self.data['apps']['apps'].append(dict(id='edit.desktop', name='Editor'))
        with patch('builtins.open', side_effect=AssertionError):
            p = self.palette('editor')
            self.assertEqual({row.id[0] for row in p.browser.visible}, {'open', 'command', 'windows', 'files'})
            self.assertEqual(p.browser.selected, ('open', '@edit.desktop'))
            self.assertIn('App · Editor', self.draw())
            self.view.key('\x15')
            p.paste('dsgn')
            self.assertEqual({row.id[0] for row in p.browser.visible}, {'open', 'windows', 'files'})
            self.assertEqual(sum(row.id[0] == 'files' for row in p.browser.visible), 1)
            self.view.key('\x15')
            p.paste('type:file dsgn')
            self.assertIn('› File · Design', self.draw(12, 24))
            self.assertIn('Quick Look', self.draw())
            self.view.key('\n')
        self.assertIsNone(self.view.picker)
        self.assertEqual(console_tui.parse(self.view.line), ['files', str(self.file)])
        self.assertFalse(self.view.history)
        self.assertEqual({tuple(call.args[0]) for call in self.rpc.call_args_list},
                         {('status',), ('windows',), ('apps',)})
        self.fetch.assert_called_once_with(['status'])

    def test_arguments_rank_complete_and_never_run(self):
        self.desktop()
        self.view.history.extend(['/windows', '/workspace list', '/workspace switch Research',
                                  '/quiet 30m', '/quiet 30m', '/quiet off'])
        p = self.palette()
        self.assertEqual(p.browser.selected, ('command', 'quiet'))
        self.assertIn('Active · Editor', self.draw())
        self.assertIn('/project  ·  Editor', self.draw())
        self.rpc.reset_mock()
        p.paste('w')
        self.assertEqual(p.browser.selected, ('command', 'workspace'))
        self.view.key('\x15')
        p.paste('quiet ')
        self.assertEqual(p.browser.visible[0].label, '/quiet 30m')
        self.view.key('3')
        self.assertIn('0m', self.draw())
        self.rpc.assert_not_called()
        self.view.key('\n')
        self.assertEqual(self.view.line, '/quiet 30m ')
        for query, argv in [
            ('/settings set appearance.mode d', ['settings', 'set', 'appearance.mode', 'dark']),
            ('audio volume 4', ['audio', 'volume', '40']),
            ('open dsgn', ['open', "@Ada's Studio.desktop"]),
            ('windows tile dsgn', ['windows', 'tile', '@8']),
            ('windows focus @8', ['windows', 'focus', '@8']),
            ('files "Design team', ['files', str(self.file)]),
        ]:
            with self.subTest(query=query):
                self.view.set_line('')
                self.palette(query)
                self.view.key('\n')
                self.assertEqual(console_tui.parse(self.view.line), argv)
                self.assertIsNone(self.view.pending)
        self.fetch.assert_called_once_with(['status'])

    def test_examples_and_menus_work_without_a_desktop(self):
        p = self.palette('quiet')
        self.assertIn('Ctrl+E Example', self.draw(12, 24))
        self.view.key(curses.KEY_RIGHT)
        self.assertIn('Use example', self.draw(12, 24))
        p.paste('ignored')
        self.view.key(curses.KEY_END)
        self.view.key('\n')
        self.assertEqual(self.view.line, '/quiet 30m')
        self.view.key(curses.KEY_BACKSPACE)
        self.assertEqual(self.view.line, '/quiet 30')
        self.palette('hlth')
        self.view.key('\x05')
        self.assertEqual(self.view.line, '/health save Morning')
        self.palette('/theme d')
        self.view.key('\t')
        self.assertEqual(self.view.line, '/theme dark ')
        self.fetch.assert_called_once_with(['status'])

    def test_palette_track_right_click_and_file_actions(self):
        self.desktop()
        v = self.view
        p = self.palette()
        self.draw(12, 24)
        x, y = max(p.browser.track, key=p.browser.track.get)
        with patch('curses.getmouse', return_value=(0, x, y, 0, curses.BUTTON1_DOUBLE_CLICKED)):
            v.key(curses.KEY_MOUSE)
        self.assertEqual(p.index, len(p.browser.visible)-1)
        self.assertIs(v.picker, p)
        self.draw(12, 24)
        with patch('curses.getmouse', return_value=(0, 4, 4, 0, curses.BUTTON3_CLICKED)):
            v.key(curses.KEY_MOUSE)
        self.assertTrue(p.browser.stack)
        v.key('\x1b')
        self.assertFalse(p.browser.stack)
        v.key('\x1b')
        (self.root/'Floor plan.pdf').touch()
        v.key('\x0f')
        v.picker.paste('floor')
        self.assertNotIn('Quick Look', self.draw())
        with patch('curses.getmouse', return_value=(0, 4, 5, 0, curses.BUTTON3_CLICKED)):
            v.key(curses.KEY_MOUSE)
        self.assertIn('Fill path', self.draw())
        self.assertNotIn('Quick Look', self.draw())
        v.key('\x1b')
        self.assertIsNotNone(v.picker)
        self.assertFalse(v.line)

    def test_duplicate_names_follow_ids_over_reorder_and_reject_replacement(self):
        self.desktop()
        v = self.view
        p = self.palette('type:app designer')
        self.draw()
        with patch('curses.getmouse', return_value=(0, 4, 5, 0, curses.BUTTON1_CLICKED)):
            v.key(curses.KEY_MOUSE)
        self.assertEqual(p.browser.selected, ('open', '@second.desktop'))
        v.key(curses.KEY_RIGHT)
        self.data['apps']['apps'].reverse()
        p.refresh()
        self.assertIn('Launch', self.draw(12, 24))
        self.assertEqual(p.index, 0)
        v.key(curses.KEY_RIGHT)
        self.fetch.assert_called_once_with(['status'])
        self.data['apps']['apps'].pop(0)
        v.key('\n')
        self.assertFalse(p.browser.stack or p.browser.selected)
        v.key('\n')
        self.fetch.assert_called_once_with(['status'])
        v.key(curses.KEY_DOWN)
        self.fetch.side_effect = None
        self.fetch.return_value = dict(lines=['Launched'], dnd=False, personal=True, sharing=False)
        v.key('\n')
        self.fetch.assert_any_call(['open', "@Ada's Studio.desktop"], interactive=True)
        self.assertIsNone(v.picker)

    def test_window_rechecks_identity_and_respects_existing_drafts(self):
        self.desktop()
        v = self.view
        v.set_line('/draft')
        p = self.palette('type:window dsgn')
        self.data['windows']['windows'][0]['title'] = 'Design replacement'
        v.key('\t')
        self.assertFalse(p.browser.selected)
        v.key(curses.KEY_DOWN)
        v.key('\n')
        self.assertEqual(console_tui.parse(v.line), ['windows', 'focus', '@8'])
        self.fetch.assert_called_once_with(['status'])
        v.set_line('')
        self.palette('type:window dsgn')
        self.fetch.side_effect = None
        self.fetch.return_value = dict(lines=['Focused'], dnd=False, personal=True, sharing=False)
        v.key('\n')
        self.fetch.assert_any_call(['windows', 'focus', '@8'], interactive=True)

    def test_file_identity_revokes_a_preview_or_draft(self):
        self.desktop()
        p = self.palette('type:file dsgn')
        self.view.key(curses.KEY_RIGHT)
        self.view.key(curses.KEY_END)
        replacement = self.root / 'Replacement.md'
        replacement.touch()
        replacement.replace(self.file)
        with patch('console_quicklook.QuickLook') as preview:
            self.view.key('\n')
            preview.assert_not_called()
            self.assertFalse(p.browser.stack or p.browser.selected)
            self.view.key(curses.KEY_HOME)
            self.file.unlink()
            self.view.key('\t')
            self.assertFalse(self.view.line)
            self.assertFalse(p.browser.visible)

    def test_privacy_revokes_query_menu_history_and_context(self):
        self.desktop()
        v = self.view
        v.history.extend(['/quiet on', '/quiet off'])
        for key, state in [('status', {'sharing': True}), ('status', {}), ('windows', {'locked': True}),
                           ('apps', {'redacted': True}), ('apps', {'offline': True})]:
            with self.subTest(state=state):
                v.completion_privacy({'sharing': False})
                p = self.palette('dsgn')
                self.assertIsNotNone(p.next_tick)
                v.key(curses.KEY_RIGHT)
                self.assertTrue(p.browser.stack)
                with patch.dict(self.data, {key: state}):
                    v.key('\n')
                self.assertFalse(p.rows or p.identities or p.browser.stack or p.active or p.query)
                self.assertFalse(v.line or v.history)
                self.assertNotIn('Design', self.draw())
                self.assertIn('Built-ins only', self.draw())
                self.assertIsNone(p.browser.selected)
                v.key('\n')
                p.paste('hlth')
                v.key('\t')
                self.assertEqual(v.line, '/health ')
                v.set_line('')
        self.fetch.assert_called_once_with(['status'])

    def test_final_status_check_discards_every_source(self):
        self.desktop()
        self.rpc.side_effect = [self.data['status'], self.data['windows'], self.data['apps'], OSError()]
        p = self.palette()
        self.assertFalse(p.rows or p.identities or p.active)
        self.assertNotIn('Design', self.draw())
        self.assertIsNone(p.next_tick)

    def test_refresh_preserves_custom_drafts_without_reading_templates_or_rescanning(self):
        import console_commands
        self.desktop()
        console_commands.handle(['save', 'recap', 'Private template', '{topic}'])['apply']()
        with patch('console_commands._load', side_effect=AssertionError):
            p = self.palette('recap')
            self.assertIn('/recap', self.draw())
            self.assertNotIn('Private template', self.draw())
            with patch('console_find._files', side_effect=AssertionError):
                p.refresh()
                self.view.key('\n')
        self.assertEqual(self.view.line, '/recap ')
        self.data['status']['sharing'] = True
        p = self.palette('recap')
        self.assertFalse(p.browser.visible or p.file_rows)
        self.fetch.assert_called_once_with(['status'])

    def test_compact_argument_and_handoff_to_quick_look(self):
        self.desktop()
        self.palette('/settings set appearance.mode d')
        self.assertIn('mode dark', self.draw(12, 24))
        self.view.key('\x1b')
        p = self.palette('type:note dsgn')
        self.fetch.side_effect = None
        self.fetch.return_value = self.data['status']
        self.view.key('\x0f')
        self.assertIsNotNone(self.view.quicklook)
        self.view.key('\x1b')
        self.assertEqual(p.browser.selected, ('files', str(self.file)))
        self.assertEqual(self.view.picker.query, 'type:note dsgn')
        self.view.key('\x1b')
        self.assertFalse(self.view.line or self.view.history)
