# SPDX-License-Identifier: GPL-2.0-or-later
"""Try on a Folio with an isolated bridge, wallpaper worker and appearance files."""
from copy import deepcopy
from datetime import datetime
import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

import backgrounds
from folio import Store
import settings
from test_folio_settings import Queue


class TryFolio(unittest.TestCase):
    def setUp(self):
        temp = self.enterContext(tempfile.TemporaryDirectory(dir=settings.RUNTIME))
        self.root = root = Path(temp)
        self.enterContext(patch.object(settings, 'RUNTIME', root))
        self.enterContext(patch.object(settings, 'PERSONAL', False))
        self.enterContext(patch.object(settings.input_devices, 'set_dark'))
        self.write_font = self.enterContext(patch.object(settings.input_devices, 'write'))
        self.pending = []
        self.enterContext(patch.object(settings.GLib, 'idle_add',
                                     lambda fn, *args: self.pending.append((fn, args))))
        self.owner = owner = settings.Settings.__new__(settings.Settings)
        owner.desktop = SimpleNamespace(wall_pool=Queue(), layers=Mock(), gallery=Mock(current='Prism'),
                                        background='Prism', wall_crop=(.3, .8, 1.6))
        owner.gallery = dict(current='Prism')
        owner.undo, owner.redo = [], []
        owner.folio_state = dict(folioRevision=0, folioDraft={'name': 'Draft'}, folioSelected='selected')
        owner.channel = Mock()
        owner.publish = Mock()
        owner.displays = Mock()
        owner.process = Mock()
        owner.inputs = None
        owner.usage_shown = False
        owner.fonts = ['Inter', 'Google Sans Flex']
        owner.monospace = dict(settings.BUNDLED_MONOSPACE, OtherMono='Other Mono')
        owner.terminal = dict(face='OtherMono', size=17)
        self.config = root / 'appearance.json'
        self.appearance = owner.appearance = settings.ShellAppearance(
            None, None, True, config_path=self.config, runtime_dir=root, schedule_poll_seconds=0)
        owner.appearance.owner = owner
        self.addCleanup(owner.appearance.cleanup, remove_css=True)
        owner.appearance.set_mode('light')
        self.store = Store(root / 'lumenstep/folios')
        self.pack = self.store.get('afterglow')
        self.roles = Path(settings.os.environ['XDG_RUNTIME_DIR']) / 'lumen-folio'

    def flush(self):
        while self.pending:
            fn, args = self.pending.pop(0)
            fn(*args)

    def action(self, action, value=''):
        self.owner.folio_action(self.owner.channel, action, value)
        self.flush()

    def test_try_return_preserves_draft_and_saved_preferences(self):
        old_config = self.config.read_bytes()
        before = self.appearance.folio_snapshot()
        studio = deepcopy(self.owner.folio_state)
        self.action('try', dict(self.pack, name=''))
        self.assertEqual(self.owner.desktop.background, 'Dawn')
        self.assertEqual(self.appearance.state['accent'], '9C4059')
        self.assertEqual(json.loads(self.roles.read_bytes())['surface'], '#FFF7F1')
        self.assertEqual(self.owner.terminal['face'], 'GeistMonoNFM')
        self.assertEqual(self.appearance.state.get('folio'), None)
        self.assertEqual(self.owner.folio_state['folioDraft'], studio['folioDraft'])
        self.assertEqual(self.owner.folio_state['folioSelected'], studio['folioSelected'])
        self.assertFalse(self.store.root.exists())
        self.action('return')
        self.assertEqual(self.appearance.folio_snapshot(), before)
        self.assertEqual(self.owner.terminal, dict(face='OtherMono', size=17))
        self.assertEqual(self.owner.desktop.wall_crop, (.3, .8, 1.6))
        self.assertEqual(self.config.read_bytes(), old_config)
        self.assertFalse(self.roles.exists())
        self.write_font.assert_not_called()

    def test_undo_returns_without_consuming_previous_apply(self):
        self.action('apply', 'salt-air')
        self.owner.apply_preference('accent', '#882277')
        before = self.appearance.folio_snapshot()
        undo = self.owner.undo[:]
        self.action('try', self.pack)
        self.owner.reverse_edit(False)
        self.assertEqual(self.owner.undo, undo)
        self.assertEqual(self.appearance.folio_snapshot(), before)
        self.assertFalse(self.owner.redo)

    def test_disconnect_restores_and_rejects_late_request(self):
        for finish_first in (True, False):
            channel = self.owner.channel = Mock()
            self.owner.folio_action(channel, 'try', self.pack)
            if finish_first:
                self.flush()
                self.assertEqual(self.owner.desktop.background, 'Dawn')
            self.owner.closed(channel)
            self.flush()
            channel.close.assert_called_once()
            self.assertEqual(self.owner.desktop.background, 'Prism')
            self.assertIsNone(self.owner._folio_before_try)
            self.assertFalse(self.roles.exists())

    def test_broken_picture_leaves_draft_and_desktop_alone(self):
        draft = dict(self.pack, dark=dict(self.pack['dark'], wallpaper=str(self.root / 'missing.png')))
        self.action('try', draft)
        self.assertEqual(self.owner.desktop.background, 'Prism')
        self.assertEqual(self.owner.folio_state['folioDraft'], {'name': 'Draft'})
        self.assertIn('Could not try', self.owner.folio_state['folioMessage'])

    def test_imported_and_generated_pictures_follow_the_schedule(self):
        generated = self.root / 'studio-output.png'
        backgrounds.render('Prism', 64, 48).write_to_png(str(generated))
        artwork = dict(self.pack, light=dict(self.pack['light'], wallpaper=str(generated)))
        saved = self.store.save(artwork)
        archive = self.root / 'review.lumenfolio'
        self.store.export(saved['id'], archive)
        self.action('preview', str(archive))
        imported = self.owner.folio_state['folioDraft']
        self.appearance._now_fn = lambda: datetime(2026, 1, 1, 10)
        self.appearance.set_schedule('07:00', '19:00')
        self.appearance.set_mode('auto')
        self.action('try', dict(imported, dark=dict(imported['dark'], wallpaper=str(generated))))
        self.assertEqual(self.owner.desktop.background, imported['light']['wallpaper'])
        self.appearance._now_fn = lambda: datetime(2026, 1, 1, 21)
        self.assertTrue(self.appearance.check_schedule())
        self.assertEqual(self.owner.desktop.background, str(generated))
        self.action('return')
        self.assertEqual(self.appearance.effective_scheme(), 'dark')
        self.assertEqual(self.owner.desktop.background, 'Prism')
        self.assertEqual(self.owner.folio_state['folioImport'], str(archive))
        self.assertTrue(generated.exists())

    def test_save_from_try_applies_new_folio_and_can_undo(self):
        draft = {key: value for key, value in self.pack.items() if key != 'id'}
        self.action('try', draft)
        self.action('save', draft)
        saved = self.owner.folio_state['folioSelected']
        self.assertEqual(self.appearance.state['folio'], saved)
        self.assertEqual(settings.A.load_config(self.config)['folio'], saved)
        self.assertIsNone(self.owner._folio_before_try)
        self.assertTrue(self.owner.can_undo_folio())
        self.action('undo')
        self.assertEqual(self.owner.desktop.background, 'Prism')
        self.assertNotIn('folio', self.appearance.state)

    def test_apply_cancels_pending_try(self):
        self.owner.folio_action(self.owner.channel, 'try', self.pack)
        self.action('apply', 'salt-air')
        self.assertIsNone(self.owner._folio_before_try)
        self.assertEqual(self.appearance.state['folio'], 'salt-air')
        self.assertEqual(len(self.owner.undo), 1)


if __name__ == '__main__':
    unittest.main()
