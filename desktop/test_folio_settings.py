# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the Settings bridge without a running desktop."""
from datetime import datetime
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

    def test_schedule_and_restore(self):
        a = self.owner.appearance
        a._now_fn = lambda: datetime(2026, 1, 1, 10)
        a.set_schedule('07:00', '19:00')
        a.set_mode('auto')
        self.action('apply', 'afterglow')
        a._now_fn = lambda: datetime(2026, 1, 1, 21)
        self.assertTrue(a.check_schedule())
        self.assertEqual(self.owner.desktop.background, 'Dusk')
        self.assertTrue(self.owner.desktop.layers.update_wallpaper.call_args.kwargs['automatic'])
        a.override('wallpaper')
        config = self.root / 'appearance.json'
        self.assertTrue(settings.A.save_config(config, a.state))
        a._state = settings.A.load_config(config)
        self.owner.desktop.background = 'Prism'
        self.action('restore', a.state['folio'])
        self.assertEqual(self.owner.desktop.background, 'Prism')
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
            self.action('apply', installed)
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
