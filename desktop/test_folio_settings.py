# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the Settings bridge without a running desktop."""
from datetime import datetime
import json
import os
from pathlib import Path
import sys
from concurrent.futures import Future
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()
import settings
import backgrounds


class Queue:
    def submit(self, work):
        f = Future()
        try:
            f.set_result(work())
        except Exception as e:
            f.set_exception(e)
        return f


class Folios(unittest.TestCase):
    def setUp(self):
        self.root = Path(os.environ['XDG_RUNTIME_DIR'])
        owner = self.owner = settings.Settings.__new__(settings.Settings)
        owner.desktop = SimpleNamespace(wall_pool=Queue(), layers=Mock(),
                                        gallery=backgrounds.Gallery(False), background='Dusk')
        owner.gallery = {}
        owner.undo, owner.redo = [], []
        owner.folio_state = dict(folioRevision=0)
        owner.channel = object()
        owner.publish = Mock()
        owner.fonts = ['Inter', 'Google Sans Flex']
        self.enterContext(patch.object(settings, 'PERSONAL', False))
        self.enterContext(patch.object(settings.GLib, 'idle_add', lambda fn, *args: fn(*args)))
        self.enterContext(patch.object(settings.input_devices, 'set_dark'))
        owner.appearance = settings.ShellAppearance(None, None, False, schedule_poll_seconds=0)
        owner.appearance.owner = owner
        self.addCleanup(owner.appearance.cleanup, remove_css=True)
        self.action('list')

    def action(self, key, value=None):
        self.owner.folio_action(self.owner.channel, key, value)
        return self.owner.folio_state

    def test_studio_jobs(self):
        import threading
        ready = threading.Event()
        owner = self.owner
        def run(action, request):
            ready.clear()
            owner.publish.side_effect = lambda: ready.set() if not owner.folio_state['studioBusy'] else None
            owner.studio_action(owner.channel, action, request)
            self.assertTrue(ready.wait(12))
            self.assertFalse(owner.folio_state['studioError'])
            return owner.folio_state['studioResults']
        results = run('imagine', dict(model='offline', prompt='Forest at dawn', images=True))
        self.assertEqual(len(results), 3)
        path = Path(results[0]['light']['wallpaper'])
        self.assertTrue(path.exists())
        second = results[0]['dark']['wallpaper']
        draft = self.action('picture', [str(path), second])['folioDraft']
        self.assertEqual((draft['light']['wallpaper'], draft['dark']['wallpaper']), (str(path), second))
        palettes = run('palettes', results[0])
        self.assertEqual(len(palettes), 4)
        self.assertEqual(palettes[1]['light']['wallpaper'], str(path))
        run('dismiss', '')
        self.assertFalse(path.exists())

    def test_application_palettes(self):
        a = self.owner.appearance
        path = self.root / 'lumen-folio'

        def contrast(face, fg, bg):
            return settings.A.contrast_ratio(*(settings.A.hex_to_rgb(face[k]) for k in (fg, bg)))

        for pack in self.owner.folio_state['folios']:
            self.action('apply', pack['id'])
            for mode in ('light', 'dark'):
                a.set_mode(mode)
                roles = json.loads(path.read_bytes())
                self.assertLessEqual(path.stat().st_size, 2048)
                terminal, browser = roles['terminal'], roles['browser']
                self.assertEqual(browser['scheme'], mode)
                self.assertEqual(terminal['background'], browser['toolbar'])
                self.assertEqual(len(terminal['ansi']), 16)
                self.assertEqual(len(set(terminal['ansi'])), 16)
                for index in (*range(1, 7), *range(8, 15)):
                    self.assertGreaterEqual(contrast(dict(fg=terminal['ansi'][index],
                                                          bg=terminal['background']), 'fg', 'bg'), 4.5)
                for face in (browser, terminal):
                    self.assertGreaterEqual(contrast(face, 'selectionText', 'selection'), 4.5)
                    self.assertGreaterEqual(contrast(face, 'foreground', 'background'), 4.5)
                self.assertGreaterEqual(contrast(terminal, 'cursor', 'background'), 3)
                self.assertGreaterEqual(contrast(browser, 'foreground', 'field'), 4.5)

    def test_terminal_colors_are_independent(self):
        owner = self.owner
        a = owner.appearance
        path = self.root / 'lumen-folio'
        a.set_mode('dark')
        self.action('apply', 'salt-air')
        dark = json.loads(path.read_bytes())
        a.set_mode('light')
        light = json.loads(path.read_bytes())
        owner.dispatch(owner.channel, ['terminalColors', 1])
        self.assertEqual(json.loads(path.read_bytes()), dict(light, terminal=dark['terminal']))
        owner.reverse_edit(False)
        self.assertEqual(json.loads(path.read_bytes()), light)
        owner.reverse_edit(True)
        self.action('apply', 'afterglow')
        self.action('undo')
        self.assertEqual(json.loads(path.read_bytes()), dict(light, terminal=dark['terminal']))
        owner.apply_preference('terminalColors', 2)
        a.set_mode('dark')
        self.assertEqual(json.loads(path.read_bytes()), dict(dark, terminal=light['terminal']))
        owner.apply_preference('terminalColors', 3)
        self.assertNotIn('terminal', json.loads(path.read_bytes()))
        config = self.root / 'prefs.json'
        self.assertTrue(settings.A.save_config(config, a.state))
        self.assertEqual(settings.A.load_config(config)['terminalColors'], 'classic')
        for bad in (-1, 4, 'dark', True):
            with self.assertRaises(ValueError):
                owner.apply_preference('terminalColors', bad)
        owner.apply_preference('resetTheme', True)
        self.assertFalse(path.exists())

    def test_switch(self):
        a = self.owner.appearance
        a.set_mode('light')
        self.action('apply', 'afterglow')
        self.assertEqual(a.state['accent'], '9C4059')
        self.assertEqual(self.owner.desktop.background, 'Dawn')
        self.assertIn('FFF7F1', (self.root/'lumen-folio').read_text())
        a.set_mode('dark')
        self.assertEqual(a.state['accent'], 'FFB29C')
        self.assertEqual(self.owner.desktop.background, 'Dusk')
        self.owner.apply_preference('accent', '#882277')
        a.set_mode('light')
        self.assertEqual(a.state['accent'], '882277')
        self.action('apply', 'salt-air')
        self.assertEqual(a.state['font_family'], 'Inter')
        self.action('apply', 'missing')
        self.assertEqual(a.state['folio'], 'salt-air')
        self.owner.apply_preference('resetTheme', True)
        self.assertNotIn('folio', a.state)
        self.assertFalse((self.root/'lumen-folio').exists())

    def test_studio_copy_edit_active_and_retire(self):
        from folio import Store
        owner = self.owner
        owner.appearance.set_mode('light')
        state = owner.folio_state
        base = state['folios'][0]
        self.assertTrue(base['builtin'])
        draft = dict(base, name='Apricot', source=base['id'])
        draft.pop('id')
        draft['light'] = dict(base['light'], zoom=2, x=.35, y=.75,
                              treatment='frosted', warmth=.85, translucency=.75)
        self.action('save', draft)
        original = state['folioSelected']
        self.assertNotIn('folio', owner.appearance.state)
        saved = next(p for p in state['folios'] if p['id'] == original)
        self.assertFalse(saved['builtin'])
        self.action('reveal', 'iris')
        self.action('apply', dict(id=original, x=177, y=205))
        self.assertEqual(owner.desktop.wall_crop, (.35, .75, 2))
        args = owner.desktop.layers.update_wallpaper.call_args.kwargs
        self.assertEqual((args['origin'], args['preference']), ((177, 205), 'iris'))
        self.assertAlmostEqual(owner.appearance.effective_palette()['dock_fill'][3], .76)
        self.assertIn('frosted', (self.root/'lumen-folio').read_text())
        with patch.object(Store, 'delete') as trash:
            self.action('delete', original)
            trash.assert_not_called()
            self.action('save', dict(saved, name='Sunlit'))
            trash.assert_called_once_with(original)
        self.assertEqual(owner.appearance.state['folio'], state['folioSelected'])
        self.assertNotIn(original, [p['id'] for p in state['folios']])
        self.assertIn('Sunlit', [p['name'] for p in state['folios']])

    def test_undo_first_switch_restores_plain_desktop_and_redo(self):
        owner = self.owner
        owner.desktop.background = 'Prism'
        owner.desktop.wall_crop = (.3, .8, 1.6)
        owner.terminal = dict(face='OtherMono', size=17)
        owner.monospace = dict(settings.BUNDLED_MONOSPACE, OtherMono='Other Mono')
        self.enterContext(patch.object(settings.input_devices, 'write'))
        owner.appearance.set_accent('991122')
        before = owner.appearance.folio_snapshot()
        self.action('apply', 'afterglow')
        self.assertTrue(owner.can_undo_folio())
        self.assertEqual(owner.terminal['face'], 'GeistMonoNFM')
        self.action('undo')
        self.assertFalse(owner.can_undo_folio())
        self.assertEqual(owner.appearance.folio_snapshot(), before)
        self.assertEqual(owner.terminal, dict(face='OtherMono', size=17))
        self.assertFalse((self.root/'lumen-folio').exists())
        self.assertEqual(owner.gallery['current'], 'Prism')
        owner.reverse_edit(True)
        self.assertEqual(owner.appearance.state['folio'], 'afterglow')
        self.assertTrue((self.root/'lumen-folio').exists())

    def test_undo_preserves_overrides_and_current_schedule(self):
        owner = self.owner
        a = owner.appearance
        a.set_mode('light')
        self.action('apply', 'afterglow')
        owner.apply_preference('accent', '#882277')
        a.override('wallpaper')
        owner.desktop.background = 'Prism'
        self.action('apply', 'salt-air')
        self.action('apply', 'missing')
        a.set_mode('dark')
        self.action('undo')
        self.assertEqual(a.state['folio'], 'afterglow')
        self.assertEqual(a.state['folioOverrides'], ['accent', 'wallpaper'])
        self.assertEqual(a.state['accent'], '882277')
        self.assertEqual(owner.desktop.background, 'Prism')
        self.assertEqual(a.effective_scheme(), 'dark')
        owner.reverse_edit(True)
        self.assertEqual(a.state['folio'], 'salt-air')
        self.assertEqual(owner.desktop.background, 'Aurora')

    def test_undo_rechecks_choice_before_worker_finishes(self):
        owner = self.owner
        self.action('apply', 'afterglow')
        pending = []
        with patch.object(settings.GLib, 'idle_add', lambda fn, *args: pending.append((fn, args))):
            self.action('undo')
            owner.apply_preference('accent', '#882277')
            while pending:
                fn, args = pending.pop(0)
                fn(*args)
        self.assertEqual(owner.appearance.state['folio'], 'afterglow')
        self.assertEqual(owner.appearance.state['accent'], '882277')
        self.assertFalse(owner.can_undo_folio())
        self.assertIn('unavailable', owner.folio_state['folioMessage'])

    def test_shortcut_expires_without_removing_menu_undo(self):
        owner = self.owner
        self.action('apply', 'salt-air')
        owner._folio_deadline = 0
        self.assertFalse(owner.can_undo_folio())
        self.action('undo')
        self.assertEqual(owner.appearance.state['folio'], 'salt-air')
        owner.reverse_edit(False)
        self.assertNotIn('folio', owner.appearance.state)

    def test_rapid_choices_skip_superseded_desktops(self):
        pending = []
        owner = self.owner
        with patch.object(settings.GLib, 'idle_add', lambda fn, *args: pending.append((fn, args))):
            for name in ('afterglow', 'salt-air', 'letterpress'):
                self.action('apply', name)
            self.assertNotIn('folio', owner.appearance.state)
            while pending:
                fn, args = pending.pop(0)
                fn(*args)
        self.assertEqual(owner.appearance.state['folio'], 'letterpress')
        owner.desktop.layers.update_wallpaper.assert_called_once()

    def test_shell_materials_keep_panel_legible(self):
        for mode in ('light', 'dark'):
            face = self.owner.folio_state['folios'][0][mode]
            for finish in ('tinted', 'plain', 'frosted'):
                face.update(treatment=finish, translucency=1, warmth=-1)
                palette = settings.A.compute_palette(mode, 'FFFFFF', finish == 'tinted', face)
                alpha = palette['panel_fill'][3]
                bg = settings.A._mix_rgb((255, 255, 255), palette['panel_rgb'], alpha)
                self.assertGreaterEqual(settings.A.contrast_ratio(palette['panel_fg'], bg), 4.5)
                self.assertEqual(palette['dock_fill'][3] == 1, finish == 'plain')

    def test_reveal_preference_is_local(self):
        self.action('reveal', 'horizon')
        self.action('reveal', 'bogus')
        self.action('apply', 'salt-air')
        config = self.root / 'reveals.json'
        self.assertTrue(settings.A.save_config(config, self.owner.appearance.state))
        self.assertEqual(settings.A.load_config(config)['folioReveal'], 'horizon')
        self.assertEqual(settings.A.sanitize_state({'folioReveal': 1})['folioReveal'], 'surprise')
        self.assertNotIn('folioReveal', self.owner.appearance.pack)

    def test_schedule_and_restore(self):
        a = self.owner.appearance
        a._now_fn = lambda: datetime(2026, 1, 1, 10)
        a.set_schedule('07:00', '19:00')
        a.set_mode('auto')
        self.action('apply', 'afterglow')
        roles = self.root / 'lumen-folio'
        self.owner.apply_preference('terminalColors', 2)
        day = json.loads(roles.read_bytes())
        a._now_fn = lambda: datetime(2026, 1, 1, 21)
        self.assertTrue(a.check_schedule())
        night = json.loads(roles.read_bytes())
        self.assertEqual(night['terminal'], day['terminal'])
        self.assertEqual(night['browser']['scheme'], 'dark')
        self.assertNotEqual(night['browser']['toolbar'], day['browser']['toolbar'])
        self.assertEqual(self.owner.desktop.background, 'Dusk')
        self.assertTrue(self.owner.desktop.layers.update_wallpaper.call_args.kwargs['automatic'])
        a.override('wallpaper')
        config = self.root / 'appearance.json'
        self.assertTrue(settings.A.save_config(config, a.state))
        a._state = settings.A.load_config(config)
        self.owner.desktop.background = 'Prism'
        self.action('restore', a.state['folio'])
        self.assertEqual(self.owner.desktop.background, 'Prism')
        self.assertEqual(json.loads(roles.read_bytes()), night)
        self.assertEqual(a.state['mode'], 'auto')
        self.assertEqual(a.state['accent'], 'FFB29C')

    def test_embedded_fonts_follow_the_selected_pack(self):
        import subprocess
        from folio import Store
        owner = self.owner
        owner.monospace = dict(settings.BUNDLED_MONOSPACE)
        original = Store(self.root / 'original')
        pack = original.get('afterglow')
        pack['light']['heading'] = 'DejaVu Serif'
        self.action('save', dict(pack, name='Book Club'))
        state = owner.folio_state
        path = str(self.root / 'book.lumenfolio')
        self.action('share', dict(id=state['folioSelected'], path=path, confirmed=True,
                                  fonts=['/usr/share/fonts/truetype/dejavu/DejaVuSerif.ttf'],
                                  license='/usr/share/doc/fonts-dejavu-core/copyright'))
        config = self.root / 'session.conf'
        config.write_text('<fontconfig><include>fonts.conf</include></fontconfig>')

        def included():
            listing = subprocess.check_output(['fc-list', '--format', '%{file}\n'], text=True)
            return '/fonts/0.ttf' in listing

        with patch.dict(os.environ, FONTCONFIG_FILE=str(config), LUMEN_FOLIO_CONFIG=str(config)):
            self.action('preview', path)
            self.assertEqual(state['folioDraft']['fonts'][0]['family'], 'DejaVu Serif')
            self.action('install', path)
            self.assertFalse(included())
            installed = state['folioSelected']
            self.action('apply', installed)
            self.assertTrue(included())
            self.action('apply', 'afterglow')
            self.assertFalse(included())
            self.action('undo')
            self.assertTrue(included())
            owner.apply_preference('resetTheme', True)
            self.assertFalse(included())

    def test_files_review_only(self):
        from widgets import WidgetBroker
        broker = SimpleNamespace(is_locked=lambda: False, desktop=SimpleNamespace(settings=Mock()))
        path = str(self.root / 'review.lumenfolio')
        response = WidgetBroker._handle_client_op(broker, dict(op='folio_preview', path=path))
        self.assertTrue(response['ok'])
        broker.desktop.settings.open_folio.assert_called_once_with(path)

    def test_round_trip(self):
        state = self.owner.folio_state
        pack = state['folios'][0]
        self.assertTrue(Path(pack['dark']['preview']).is_file())
        path = str(self.root/'test.lumenfolio')
        self.action('share', dict(id=pack['id'], path=path))
        self.action('preview', path)
        self.assertEqual(state['folioDraft']['name'], 'Afterglow')
        self.action('install', path)
        self.assertTrue(state['folioSelected'])
        self.action('save', dict(pack, name='Nights'))
        self.assertIn('Nights', [f['name'] for f in state['folios']])
        self.action('picture', pack['dark']['preview'])
        self.assertIn('dark', state['folioDraft'])


if __name__ == '__main__':
    unittest.main()
