# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise staged edits, private persistence and Safe Mode chat defaults."""
import curses
import json
import os
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from assistant_broker import AssistantBroker
from console_art import Palette
from console_lists import action_command
import console_preferences as prefs
from console_rich import width


DOWN, UP, ENTER, ESC = curses.KEY_DOWN, curses.KEY_UP, '\n', '\x1b'


class ConsolePreferences(unittest.TestCase):
    def setUp(self):
        self.home = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, HOME=str(self.home), XDG_CONFIG_HOME=str(self.home),
                                     XDG_RUNTIME_DIR=str(self.home), NO_COLOR='1', LUMEN_ASSISTANT_TEST='1'))
        self.folder = self.home / 'lumenstep' / 'console'
        self.path = self.folder / 'preferences.json'
        self.catalog = dict(revision='initial', agents=[
            dict(id='provider', name='Provider', default='pro', models=[
                dict(id='pro', label='Pro', efforts=['low', 'high'], default='high'),
                dict(id='mini', label='Mini', efforts=[], default='')])])
        self.rpc = Mock(return_value=self.catalog)
        self.panel = prefs.Preferences(self.rpc)

    def keys(self, *keys):
        for key in keys[:-1]:
            self.assertIsNone(self.panel.key(key))
        return self.panel.key(keys[-1])

    def test_optional_private_storage_and_cancel(self):
        self.assertEqual(prefs.load(), prefs.defaults())
        self.assertFalse(self.keys(ENTER, DOWN, ENTER, ESC))
        self.assertFalse(self.folder.exists())
        self.panel = prefs.Preferences(self.rpc)
        saved = self.keys(ENTER, DOWN, ENTER, DOWN, ENTER, DOWN, ENTER, 's')
        self.assertEqual((saved['theme'], saved['motion']), ('ocean', 'reduced'))
        self.assertEqual(prefs.load(), saved)
        self.assertEqual(self.folder.stat().st_mode & 0o777, 0o700)
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.panel = prefs.Preferences(self.rpc)
        self.assertFalse(self.keys('r', ESC))
        self.assertEqual(prefs.load(), saved)
        self.panel = prefs.Preferences(self.rpc)
        self.assertEqual(self.keys('r', 's'), prefs.defaults())
        self.rpc.assert_not_called()

    def test_local_model_opt_in_preserves_existing_settings(self):
        saved = self.keys(ENTER, DOWN, ENTER, 's')
        del saved['local_model']
        self.path.write_text(json.dumps(saved))
        self.panel = prefs.Preferences(self.rpc)
        self.assertEqual(self.panel.values, dict(saved, local_model=False))
        self.keys(DOWN, DOWN, DOWN, ENTER, DOWN, ENTER)
        with patch('console_inference.paths', side_effect=ValueError('Missing model')):
            self.assertIsNone(self.keys('s'))
        self.assertFalse(prefs.load()['local_model'])
        with patch('console_inference.paths'):
            self.assertTrue(self.keys('s')['local_model'])
        self.assertEqual(prefs.load(), dict(saved, local_model=True))

    def test_shortcuts_only_open_known_views(self):
        saved = self.keys(DOWN, DOWN, DOWN, DOWN, ENTER, DOWN, ENTER, 's')
        self.assertEqual(prefs.shortcut(saved, curses.KEY_F2), '/agents')
        self.assertEqual(prefs.shortcut(saved, curses.KEY_F6), '/preferences')
        self.assertIsNone(prefs.shortcut(saved, 'y'))
        saved['shortcuts'][0] = '/quiet off'
        self.assertIsNone(prefs.shortcut(saved, curses.KEY_F2))
        self.path.write_text(json.dumps(saved))
        self.assertEqual(prefs.load(), prefs.defaults())

    def test_view_shortcuts_accept_only_the_exact_commands(self):
        values = prefs.defaults()
        for view in ('today', 'inbox', 'context', 'sidebar', 'themes', 'dev failures', 'dev release'):
            for suffix in ('', ' extra'):
                line = '/' + view + suffix
                values['shortcuts'][0] = line
                self.assertEqual(bool(prefs.shortcut(values, curses.KEY_F2)), not suffix)
                self.assertEqual(bool(action_command(line)), not suffix)

    def test_gallery_apply_cancel_and_concurrent_edits(self):
        self.panel = prefs.Preferences(self.rpc, gallery=True)
        self.assertFalse(self.keys(DOWN, ' ', ESC))
        self.assertFalse(self.path.exists())
        self.panel = prefs.Preferences(self.rpc, gallery=True)
        self.assertEqual(self.keys(DOWN, ENTER), dict(prefs.defaults(), theme='ocean'))
        self.panel = prefs.Preferences(self.rpc, gallery=True)
        self.assertEqual(self.panel.preview, 'ocean')
        other = prefs.Preferences(self.rpc)
        other.values['motion'] = 'reduced'
        saved = other.key('s')
        self.assertIsNone(self.keys(DOWN, ENTER))
        self.assertIn('changed', self.panel.note)
        self.assertEqual(prefs.load(), saved)
        self.path.write_bytes(b'{')
        self.panel = prefs.Preferences(self.rpc, gallery=True)
        self.assertIsNone(self.keys(DOWN, ENTER))
        self.assertIn('/preferences', self.panel.note)
        self.assertEqual(self.path.read_bytes(), b'{')
        self.rpc.assert_not_called()

    def test_no_color_gallery_click_preview_is_inert_double_click_applies(self):
        view = SimpleNamespace(screen=Mock(), palette=Palette())
        self.panel = prefs.Preferences(self.rpc, gallery=True)
        def click(x, y, button):
            self.panel.draw(view, lambda *args: None, 22, 80)
            with patch('curses.getmouse', return_value=(0, x, y, 0, button)):
                return self.keys(curses.KEY_MOUSE)
        row = 3 + prefs.THEMES.index('meadow')
        click(25, row, curses.BUTTON1_CLICKED)
        self.assertEqual(self.panel.preview, 'meadow')
        self.assertFalse(self.panel.still)
        click(49, 5, curses.BUTTON1_DOUBLE_CLICKED)
        self.assertEqual(self.panel.preview, 'meadow')
        self.assertFalse(self.path.exists())
        saved = click(4, row+1, curses.BUTTON1_DOUBLE_CLICKED)
        self.assertEqual(saved['theme'], 'glacier')
        self.assertEqual(prefs.load(), saved)
        self.rpc.assert_not_called()

    def test_new_chats_only_and_catalog_recheck(self):
        self.keys(DOWN, DOWN, ENTER, DOWN, ENTER, ENTER, ENTER)
        self.assertEqual(self.panel.values['preferred'], ['provider', 'pro', 'high'])
        self.assertFalse(self.path.exists())
        self.rpc.assert_called_once_with(['_chat', 'catalog'])
        self.rpc.return_value = dict(self.catalog, revision='changed')
        self.assertIsNone(self.keys('s'))
        self.assertIn('changed', self.panel.note)
        self.assertFalse(self.path.exists())
        saved = self.keys(ENTER, ENTER, DOWN, ENTER, 's')
        self.assertEqual(saved['preferred'], ['provider', 'mini', ''])
        self.assertEqual(prefs.load(), saved)
        self.rpc.side_effect = RuntimeError('Offline')
        self.panel = prefs.Preferences(self.rpc)
        self.assertEqual(self.keys(DOWN, DOWN, ENTER, ENTER, 's'), prefs.defaults())

    def test_live_broker_selection_creates_an_independent_safe_thread(self):
        desk = Mock()
        desk.mcp.config.enabled = False
        b = AssistantBroker(desk, runtime_dir=self.home, out_dir=self.home, home_dir=self.home,
                            pref_path=self.home/'config', threads_path=self.home/'threads', personal=True)
        self.addCleanup(b.shutdown)
        submit = self.enterContext(patch.object(b._pool, 'submit'))
        b.config.full_access_default = True
        parent = b.active_thread_id
        b.threads[0]['draft_text'] = 'Do not discard'
        self.panel = prefs.Preferences(lambda args: b.console_request(args[1:]))
        self.keys(DOWN, DOWN, ENTER, DOWN, ENTER, ENTER)
        if self.panel.menu == 'effort':
            self.keys(ENTER)
        saved = self.keys('s')
        self.assertEqual(len(b.threads), 1)
        new = b.console_request(['new', *saved['preferred']])
        self.assertEqual([new[k] for k in ('provider', 'model', 'effort')], saved['preferred'])
        self.assertEqual(new['mode'], 'safe')
        self.assertEqual(b.active_thread_id, parent)
        self.assertEqual(b.threads[1]['draft_text'], 'Do not discard')
        self.assertEqual(new['folders'], [str(self.home/'LumenStep/Assistant'/new['id'])])
        with patch.object(b, 'providers_snapshot', return_value=[]), self.assertRaises(ValueError):
            b.console_request(['new', *saved['preferred']])
        self.assertEqual(len(b.threads), 2)
        submit.assert_not_called()

    def test_cancel_model_and_effort_selection(self):
        self.keys(DOWN, DOWN, ENTER, DOWN, ENTER, ENTER)
        for mode in ('model', 'agent', ''):
            self.keys(ESC)
            self.assertEqual(self.panel.menu, mode)
        self.assertEqual(self.panel.values, prefs.defaults())

    def test_stale_copy_and_invalid_data(self):
        other = prefs.Preferences(self.rpc)
        self.keys(ENTER, DOWN, ENTER, 's')
        self.assertIsNone(other.key('s'))
        self.assertIn('changed', other.note)
        self.assertEqual(prefs.load()['theme'], 'ocean')
        for raw in [b'{', b' ' * 9000, b'[' * 1200,
                    json.dumps(dict(prefs.defaults(), preferred=['a', 'b', '\x1b'])).encode()]:
            self.path.write_bytes(raw)
            self.assertEqual(prefs.load(), prefs.defaults())
            self.panel = prefs.Preferences(self.rpc)
            self.assertIsNone(self.keys('s'))
            self.assertEqual(self.path.read_bytes(), raw)
            self.assertEqual(self.keys('r', 's'), prefs.defaults())

    def test_unsafe_storage_cannot_overwrite_files(self):
        self.keys('s')
        self.folder.chmod(0o755)
        with self.assertRaises(ValueError):
            prefs.Preferences(self.rpc)
        self.folder.chmod(0o700)
        self.path.chmod(0o644)
        with self.assertRaises(ValueError):
            prefs.Preferences(self.rpc)
        self.path.unlink()
        target = self.home/'target'
        target.write_text('preserve')
        self.path.symlink_to(target)
        self.assertEqual(prefs.load(), prefs.defaults())
        with self.assertRaises(ValueError):
            prefs.Preferences(self.rpc)
        self.assertEqual(target.read_text(), 'preserve')

    def test_mouse_and_compact_navigation_without_io_on_redraw(self):
        view = SimpleNamespace(palette=Palette(), screen=Mock())
        for h, w in ((24, 80), (12, 24)):
            def put(y, x, text, style):
                self.assertTrue(0 <= y < h and 0 <= x < w-1, (x, y, text))
                self.assertLessEqual(x+width(text), w-1, text)
            self.panel = prefs.Preferences(self.rpc)
            self.panel.draw(view, put, h, w)
            y = next(y for y, i in self.panel.cells.items() if i == 3)
            with patch.object(curses, 'getmouse', return_value=(0, 5, y, 0, curses.BUTTON1_CLICKED)):
                self.keys(curses.KEY_MOUSE)
            self.assertEqual(self.panel.row, 3)
            self.assertFalse(self.panel.menu)
            self.keys(ENTER)
            for _ in range(10):
                self.panel.draw(view, put, h, w)
                self.assertIn(self.panel.index, self.panel.cells.values())
                self.keys(DOWN)
        self.rpc.assert_not_called()
        self.assertFalse(self.path.exists())

    @patch('console_tui.execute', return_value=dict(lines=['Desk'], dnd=False, personal=True))
    def test_console_applies_only_saved_choices_and_protects_drafts(self, execute):
        from console_tui import Console

        del os.environ['NO_COLOR']
        self.enterContext(patch.multiple(curses, COLORS=256, COLOR_PAIRS=256, create=True))
        self.enterContext(patch('curses.has_colors', return_value=True))
        self.enterContext(patch('curses.use_default_colors'))
        self.enterContext(patch('curses.init_pair'))
        self.enterContext(patch('curses.color_pair', side_effect=lambda i: i))
        screen = Mock()
        screen.getmaxyx.return_value = (24, 80)
        view = Console(screen)
        ramp = view.palette.ramp
        self.assertTrue(view.sweep.enabled)
        view.set_line('An unsent draft')
        view.key(curses.KEY_F6)
        self.assertIsNone(view.preferences)
        self.assertEqual(view.line, 'An unsent draft')
        view.set_line('')
        view.key(curses.KEY_F6)
        view.key(ENTER)
        view.draw()
        strips = [[c.args[3].fg for c in screen.addstr.call_args_list
                   if c.args[0] == y and c.args[2] == '▆'] for y in (4, 5, 6)]
        self.assertTrue(all(len(strip) == 12 for strip in strips))
        self.assertNotEqual(strips[0], strips[1])
        self.assertNotEqual(strips[1], strips[2])
        for key in (DOWN, ENTER, DOWN, ENTER, DOWN, ENTER):
            view.key(key)
            view.draw()
        screen.get_wch.side_effect = iter('[200~s\n\x1b[201~')
        self.assertTrue(view.read_paste())
        self.assertFalse(self.path.exists())
        self.assertEqual(ramp, view.palette.ramp)
        view.key('s')
        self.assertIsNone(view.preferences)
        self.assertNotEqual(ramp, view.palette.ramp)
        self.assertFalse(view.sweep.enabled)
        self.assertFalse(view.focus.enabled)
        self.assertEqual(Console(screen).prefs, view.prefs)
        self.assertTrue(all(c.args == (['status'],) for c in execute.call_args_list))

    def test_pointer_theme_changes_stay_private_until_save(self):
        view = SimpleNamespace(palette=Palette(), screen=Mock())
        def click(x, y, button=curses.BUTTON1_CLICKED):
            self.panel.draw(view, lambda *args: None, 24, 90)
            with patch.object(curses, 'getmouse', return_value=(0, x, y, 0, button)):
                return self.keys(curses.KEY_MOUSE)
        click(4, 3, curses.BUTTON1_DOUBLE_CLICKED)
        self.assertEqual(self.panel.menu, 'theme')
        click(3, 22)
        self.assertEqual(self.panel.index, 1)
        click(23, 3 + prefs.THEMES.index('orchid'))
        self.assertEqual(self.panel.values['theme'], 'system')
        click(15, 22)
        self.assertEqual(self.panel.values['theme'], 'orchid')
        self.assertIsNone(click(8, 23))
        self.assertFalse(self.path.exists())
        self.assertEqual(click(3, 23)['theme'], 'orchid')
        self.assertEqual(prefs.load()['theme'], 'orchid')

    def test_compact_and_wide_theme_preview_respect_reduced_motion(self):
        del os.environ['NO_COLOR']
        self.enterContext(patch.multiple(curses, COLORS=256, COLOR_PAIRS=256, create=True))
        self.enterContext(patch('curses.has_colors', return_value=True))
        self.enterContext(patch('curses.use_default_colors'))
        self.enterContext(patch('curses.init_pair'))
        self.enterContext(patch('curses.color_pair', side_effect=lambda i: i))
        view = SimpleNamespace(palette=Palette(), screen=Mock())
        self.panel.values['motion'] = 'reduced'
        self.keys(ENTER)
        for h, w in ((12, 24), (14, 42), (12, 68), (18, 68), (16, 96), (25, 122)):
            def frame(age):
                cells = {}
                def put(y, x, text, style):
                    self.assertTrue(0 <= y < h and 0 <= x < w-1)
                    self.assertLessEqual(x+width(text), w-1)
                    cells[y, x] = text, style
                self.panel.draw(view, put, h, w, age)
                return cells
            for i, theme in enumerate(prefs.THEMES):
                self.panel.index = i
                settled = frame(None)
                self.assertEqual(settled, frame(.2))
                text = ' '.join(value for value, _ in settled.values())
                self.assertIn('Preview', text)
                self.assertIn('62%', text)
                self.assertIn(theme.capitalize(), text)
                if h >= 18:
                    self.assertIn('✓ Completed', text)
                    self.assertIn('× Failed', text)
        self.assertLess(len(view.palette.pairs), 84)
        self.assertEqual(self.panel.values['theme'], 'system')
        self.assertFalse(self.path.exists())
