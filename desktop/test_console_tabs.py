# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the combined console event loop with disposable files and no login."""
import curses
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

import testenv
testenv.isolate()

import console_tabs as tabs
from console_tui import Console


class WorkspaceTests(unittest.TestCase):
    def setUp(self):
        home = self.enterContext(tempfile.TemporaryDirectory())
        self.enterContext(patch.dict(os.environ, HOME=home, XDG_STATE_HOME=home, XDG_CONFIG_HOME=home,
                                     NO_COLOR='1', LUMEN_REDUCED_MOTION='1'))
        self.fetch = self.enterContext(patch('console_tui.execute', return_value=dict(
            lines=['Desk'], personal=True, dnd=False, sharing=False)))
        self.enterContext(patch('console_home.cache_summary'))
        self.screen = Mock()
        self.screen.getmaxyx.return_value = 26, 115
        self.screen.getyx.return_value = 5, 4
        self.first = Console(self.screen)
        self.ws = tabs.Workspace(self.first)
        self.addCleanup(self.ws.stop)

    def command(self, line):
        pane = self.ws.tab.current
        pane.set_line(line)
        return pane.submit()

    def draw(self):
        self.screen.reset_mock()
        self.ws.draw_frame()
        return ' '.join(c.args[2] for c in self.screen.addstr.call_args_list)

    def test_isolation_resize_and_close(self):
        ws = self.ws
        self.first.set_line('/help windows')
        self.first.sessions.remember_local('/files private')
        ws.dispatch(curses.KEY_F7)
        other = ws.tab.current
        self.assertFalse(other.line or other.history)
        ws.dispatch(curses.KEY_F9)
        self.assertIn('Pane 2/2', self.draw())
        self.assertIsNotNone(ws.divider)
        ws.dispatch(curses.KEY_F10)
        self.draw()
        self.assertIsNone(ws.divider)
        ws.dispatch(curses.KEY_F10)
        self.screen.getmaxyx.return_value = 16, 50
        self.draw()
        self.assertIsNone(ws.divider)
        ws.dispatch(curses.KEY_F9)
        self.assertIs(ws.tab.current, other)
        ws.dispatch(curses.KEY_F12)
        self.assertEqual(len(ws.tab.panes), 1)
        self.command('/tabs prev')
        self.assertEqual(ws.tab.current.line, '/help windows')
        ws.dispatch(curses.KEY_F12)
        self.assertEqual(len(ws.tabs), 2)
        self.first.set_line('')
        self.assertFalse(ws.dispatch('\x04'))
        self.assertEqual(len(ws.tabs), 1)
        self.assertTrue(ws.dispatch('\x04'))

    def test_exit_closes_only_the_selected_tab(self):
        self.first.set_line('/help windows')
        self.ws.dispatch(curses.KEY_F7)
        self.ws.tab.current.set_line('/exit')
        self.assertFalse(self.ws.dispatch('\n'))
        self.assertEqual(len(self.ws.tabs), 1)
        self.assertEqual(self.first.line, '/help windows')
        self.first.set_line('/quit')
        self.assertTrue(self.ws.dispatch('\n'))

    def test_mouse_switch_before_activating(self):
        ws = self.ws
        ws.dispatch(curses.KEY_F7)
        ws.dispatch(curses.KEY_F9)
        self.draw()
        with patch('curses.getmouse', return_value=(0, 7, 9, 0, curses.BUTTON1_DOUBLE_CLICKED)), \
                patch('curses.ungetmouse') as queue:
            ws.dispatch(curses.KEY_MOUSE)
            self.assertEqual(ws.tab.focus, 0)
            queue.assert_not_called()
            self.screen.get_wch.return_value = curses.KEY_MOUSE
            with patch.object(ws.tab.current, 'key') as key:
                ws.dispatch(curses.KEY_MOUSE)
                queue.assert_called_once_with(0, 7, 8, 0, curses.BUTTON1_DOUBLE_CLICKED)
                key.assert_called_once_with(curses.KEY_MOUSE)
        with patch('curses.getmouse', return_value=(0, 3, 0, 0, curses.BUTTON1_CLICKED)):
            ws.dispatch(curses.KEY_MOUSE)
            self.assertIs(ws.tab.current, self.first)

    def test_layout_never_restores_commands_or_paths(self):
        self.first.set_line('/files private')
        self.ws.dispatch(curses.KEY_F9)
        self.command('/tabs save Studio')
        self.assertEqual(tabs.names(), ['Studio'])
        file = Path.home()/'lumenstep/console-tabs/Studio.json'
        self.assertEqual(file.stat().st_mode & 0o777, 0o600)
        self.assertEqual(file.read_text(), '[["prompt", "prompt"]]')
        self.command('/tabs open Studio')
        self.assertFalse(self.ws.tab.current.line)
        self.assertEqual(len(self.ws.tab.panes), 2)
        self.assertEqual(self.first.line, '/files private')
        file.write_text('[["/open Mail"]]')
        with self.assertRaises(ValueError):
            tabs.saved('open', 'Studio')
        with self.assertRaises(ValueError):
            tabs.saved('save', '../other', [])
        self.command('/tabs remove Studio')
        self.assertTrue(file.exists())
        self.ws.dispatch('y')
        self.assertFalse(file.exists())

    def test_maximum_saved_layout_reopens_from_welcome(self):
        tabs.saved('save', 'Full', [['prompt']] * tabs.MAX_TABS)
        self.command('/tabs open Full')
        self.assertEqual(len(self.ws.tabs), tabs.MAX_TABS)
        self.ws.dispatch(curses.KEY_F7)
        self.assertIn('Close a tab', self.draw())

    def test_hidden_effect_does_not_wake_the_loop(self):
        self.first.sweep.start = 1
        self.ws.dispatch(curses.KEY_F7)
        self.assertEqual(self.first.delay(visible=self.ws.visible(self.first)), -1)

    def test_diagnostic_output_and_completion(self):
        with patch('console_tabs.subprocess.Popen') as spawn:
            with self.assertRaises(ValueError):
                tabs.Check(['open', 'Mail'])
            spawn.assert_not_called()
            proc = spawn.return_value
            proc.stdout.read.side_effect = [b'example storage', b'']
            proc.poll.return_value = proc.returncode = 0
            with patch('console_tabs.os.set_blocking'):
                self.command('/bg doctor storage')
            self.assertIs(self.ws.tab.current, self.first)
            job = self.ws.tabs[1].current
            self.assertIn(job, self.ws.participants())
            job.advance()
            job.panel.next_tick = 0
            job.advance()
            self.assertIn('●2 Doctor', self.draw())
            self.ws.dispatch(curses.KEY_F8)
            self.assertIn('example storage', self.draw())
            self.fetch.return_value['sharing'] = True
            job.private_check = 0
            job.advance()
            self.assertNotIn('example storage', self.draw())
            self.assertIsNone(job.panel.proc)
            proc.stdout.close.assert_called_once()

    def test_quicklook_preserves_picker_and_revokes_preview(self):
        (Path.home()/'Field.md').write_text('# Coastal survey')
        view = self.first
        view.key('\x0f')
        view.picker.paste('Field')
        view.key(' ')
        self.assertIn('Coastal survey', self.draw())
        view.key(' ')
        self.assertEqual(view.picker.query, 'Field')
        view.key(' ')
        self.fetch.return_value['sharing'] = True
        view.preview_check = 0
        view.advance()
        self.assertIsNone(view.quicklook)
        self.assertIsNone(view.picker)
        self.assertNotIn('Coastal survey', self.draw())

    def test_transcript_to_reviewed_workflow(self):
        self.command('/theme dark')
        self.command('/quiet on')
        self.first.key('\x14')
        for key in (curses.KEY_RIGHT, curses.KEY_END, '\n'):
            self.first.key(key)
        self.assertIsNotNone(self.first.panel.workflow)
        self.ws.dispatch(curses.KEY_F12)
        self.assertIn('Finish or cancel', self.draw())
        for key in 'Studio\n':
            self.first.key(key)
        preview = self.draw()
        self.assertIn('theme dark', preview)
        self.assertIn('quiet on', preview)

    def test_handoff_rechecks_privacy_on_confirm_and_while_idle(self):
        view = self.first
        chat = view.chat = Mock(handoff=True, pinned_context=None, next_tick=None,
                                       state={'running': False}, path_draft=None)
        chat.menu.control.return_value = chat.control.return_value = False
        chat.review = ('Review', ['chat', 'send'])
        self.fetch.return_value['sharing'] = True
        with self.assertRaises(ValueError):
            view.chat_key('y')
        chat.confirm.assert_not_called()
        chat.review = ('Review', ['chat', 'send'])
        view.advance()
        self.assertIn('Hidden', self.draw())
        self.assertIsNone(chat.review)
        view.key('y')
        chat.confirm.assert_not_called()

    def test_review_cannot_remove_a_replacement_layout(self):
        self.command('/tabs save Study')
        self.command('/tabs remove Study')
        path = Path.home()/'lumenstep/console-tabs/Study.json'
        path.unlink()
        tabs.saved('save', 'Study', [['audio']])
        with self.assertRaisesRegex(ValueError, 'changed'):
            self.ws.dispatch('y')
        self.assertEqual(tabs.saved('open', 'Study'), [['audio']])

    def test_later_shortcut_survives_escape_peek(self):
        self.screen.get_wch.return_value = curses.KEY_F12
        with patch('curses.ungetch') as push_back:
            self.assertFalse(self.first.read_paste())
        push_back.assert_called_once_with(curses.KEY_F12)

    def test_file_handoff_fills_existing_attachment_without_reading_it(self):
        path = Path.home()/'Field.md'
        path.write_text('# Coastal survey')
        view = self.first
        view.chat = Mock(review=None, handoff=False, path_draft=('What should I pack?', 3), image_mode=True, attachment=None)
        view.key('\x0f')
        view.picker.paste('Field')
        view.key(' ')
        with patch('console_attachments.review') as read:
            view.key('a')
            read.assert_not_called()
        self.assertIsNone(view.picker)
        self.assertIsNone(view.quicklook)
        self.assertEqual(view.line, str(path))
        self.assertTrue(view.chat.handoff and view.chat.image_mode)
        view.key('\x1b')
        self.assertEqual((view.line, view.pos), ('What should I pack?', 3))

    def test_restored_tab_checks_current_status_on_focus(self):
        restored = self.ws.insert([['prompt']], background=True).current
        self.assertEqual(restored.context, 'Desk')
        self.fetch.return_value = dict(lines=['Studio'], personal=True, dnd=True, sharing=False)
        self.screen.get_wch.side_effect = [curses.KEY_F8, '\x04', '\x04']
        self.assertEqual(self.ws.loop(), 0)
        self.assertEqual(restored.context, 'Studio · Quiet')

    def test_stream_timeout_without_data_does_not_redraw(self):
        self.first.stream = Mock()
        self.screen.get_wch.side_effect = [curses.error(), curses.error(), '\x04']
        with patch('console_tabs.select.select', return_value=([], [], [])), \
                patch.object(self.ws, 'draw_frame', wraps=self.ws.draw_frame) as draw:
            self.assertEqual(self.ws.loop(), 0)
        self.assertEqual(draw.call_count, 1)

    def test_wheel_switches_tabs_only_in_the_strip(self):
        self.ws.dispatch(curses.KEY_F7)
        self.ws.dispatch(curses.KEY_F9)
        self.draw()
        with patch('curses.getmouse', return_value=(0, 4, 6, 0, curses.BUTTON4_PRESSED)):
            self.ws.dispatch(curses.KEY_MOUSE)
        self.assertEqual(self.ws.tab.focus, 1)
        with patch('curses.getmouse', return_value=(0, 4, 0, 0, curses.BUTTON4_PRESSED)):
            self.ws.dispatch(curses.KEY_MOUSE)
        self.assertIs(self.ws.tab.current, self.first)
