# SPDX-License-Identifier: GPL-2.0-or-later
"""Verify recent file policy commands on the private Settings bridge."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import gi
gi.require_version('Gtk', '3.0')
gi.require_version('GtkLayerShell', '0.1')
import recent_history
import settings
from ambient import Ambient


class RecentSettingsTest(unittest.TestCase):
    def setUp(self):
        self.folder = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ, XDG_STATE_HOME=str(self.folder / 'state'),
                                     XDG_DATA_HOME=str(self.folder / 'data')))
        self.view = settings.Settings.__new__(settings.Settings)
        self.view.channel = object()
        self.view.note, self.view.note_page = '', 0
        self.view.undo, self.view.redo = [], []
        self.view.desktop, self.view.appearance, self.view.inputs = Mock(), Mock(), None
        self.view.desktop.preferences.choices = {}
        self.view.publish = Mock()

    def send(self, key, value=''):
        self.view.dispatch(self.view.channel, [key, value])
        self.assertEqual(self.view.note_page, settings.PAGES['privacy'])
        return recent_history.recent_preferences()

    def test_installed_command_opens_the_privacy_page(self):
        run = self.folder / 'session'
        out = run / 'out'
        out.mkdir(parents=True)
        command = self.folder / 'lumen-settings'
        command.symlink_to(Path(__file__).resolve().parents[1] / 'login/show-apps')
        subprocess.run(['sh', command, 'privacy'], check=True,
                       env=dict(os.environ, LUMEN_INSTALLED='1', LUMEN_RUN=str(run)))
        page = (out / 'show-settings').read_text().strip()
        self.view.popover, self.view.process = None, Mock()
        self.view.process.poll.return_value = None
        self.view._restore_panel_keyboard = Mock()
        with patch.object(settings.subprocess, 'Popen'):
            self.view.show(page)
        self.view.publish.assert_called_once_with(settings.PAGES['privacy'], tab=None)

    def test_reversible_preferences_and_folder_selection(self):
        private = self.folder / 'Private work'
        private.mkdir()
        self.assertEqual(recent_history.recent_preferences(), dict(enabled=True, days=30, excluded=[]))
        self.assertEqual(self.send('recent.enabled', 0)['enabled'], False)
        self.assertEqual(self.send('undo')['enabled'], True)
        self.assertEqual(self.send('recent.days', 0)['days'], 0)
        self.assertEqual(self.send('recent.add', str(private) + '/')['excluded'], [str(private)])
        self.assertEqual(self.send('recent.add', str(private))['excluded'], [str(private)])
        self.assertEqual(self.view.note, 'This folder is already excluded.')
        # Settings puts it under the button that asked. Nothing went wrong, so it is not an error.
        self.assertEqual((self.view.note_for, self.view.note_error), ('recent.add', False))
        self.assertEqual(self.send('recent.remove', str(private))['excluded'], [])
        self.assertEqual(self.send('undo')['excluded'], [str(private)])
        self.assertEqual(self.send('redo')['excluded'], [])

    def test_assistance_requires_the_settings_channel_and_an_unlocked_session(self):
        control = self.view.desktop.ambient = Ambient(True, self.folder)
        self.addCleanup(control.shutdown)
        self.view.dispatch(object(), ['ambient.enabled', 1])
        self.assertFalse(control.snapshot()['managed'])
        self.view.dispatch(self.view.channel, ['ambient.enabled', 1])
        self.assertTrue(all(control.snapshot()[s] for s in ('documents', 'recording', 'article', 'event', 'contact', 'mail')))
        self.assertFalse(control.snapshot()['notes'])
        self.view.dispatch(self.view.channel, ['ambient.sources', 0])
        self.assertFalse(any(control.snapshot()[s] for s in ('documents', 'recording', 'article', 'event', 'contact', 'mail', 'notes')))
        for key in ('documents', 'notes', 'local_tools', 'background'):
            self.view.dispatch(self.view.channel, ['ambient.' + key, 1])
            self.assertEqual(self.view.note_page, settings.PAGES['actions'])
        self.assertTrue(control.snapshot()['documents'] and control.snapshot()['notes'])
        self.assertTrue(control.snapshot()['writing'] and control.snapshot()['meetings'])
        self.assertEqual(self.view.desktop.ambient_changed.call_count, 6)
        control.lock.touch()
        self.view.dispatch(self.view.channel, ['ambient.mail', 1])
        self.assertFalse(control.snapshot()['mail'])
        control.lock.unlink()
        self.view.dispatch(self.view.channel, ['ambient.clear', ''])
        self.assertTrue(control.snapshot()['paused'])
        self.assertFalse(control.allowed('writing'))
        self.assertEqual(self.view.undo, [])

    def test_grouped_selection_services_toggle_and_undo(self):
        from actions_broker import ActionsBroker, ProviderRegistry
        broker = ActionsBroker(self.view.desktop, self.folder, self.folder, 'Lumen', True)
        broker.registry = ProviderRegistry(config_path=self.folder / 'actions.json',
                                           providers_dir=self.folder / 'providers')
        self.view.desktop.clipboard = Mock(actions=broker)
        first, second = 'org.lumenstep.format:title-case', 'org.lumenstep.format:uppercase'
        self.view.dispatch(self.view.channel, ['actions.provider', [first, 0]])
        self.assertFalse(broker.registry.is_enabled(first))
        self.assertTrue(broker.registry.is_enabled(second))
        # Turning the group off and undoing restores the exact partial selection.
        self.view.dispatch(self.view.channel, ['actions.providers', [[first, 0], [second, 0]]])
        self.assertFalse(broker.registry.is_enabled(first) or broker.registry.is_enabled(second))
        self.view.dispatch(self.view.channel, ['undo', ''])
        self.assertFalse(broker.registry.is_enabled(first))
        self.assertTrue(broker.registry.is_enabled(second))
        self.view.dispatch(self.view.channel, ['redo', ''])
        self.assertFalse(broker.registry.is_enabled(first) or broker.registry.is_enabled(second))
        for bad in ([], [[first, 1], [first, 0]], [['unknown.id', 1]], [[first, 'yes']]):
            self.view.dispatch(self.view.channel, ['actions.providers', bad])
            self.assertEqual((self.view.note_for, self.view.note_error), ('actions.providers', True))

    def test_invalid_values_and_failed_persistence_preserve_the_effective_policy(self):
        for key, value in [('recent.enabled', '1'), ('recent.days', True), ('recent.days', 4),
                           ('recent.add', 'relative'), ('recent.add', str(self.folder / 'Missing'))]:
            with self.subTest(key=key, value=value):
                self.assertEqual(self.send(key, value), dict(enabled=True, days=30, excluded=[]))
                self.assertTrue(self.view.note.startswith('Could not'))
                self.assertEqual((self.view.note_for, self.view.note_error), (key, True))
        self.view.dispatch(object(), ['recent.enabled', 0])
        self.assertTrue(recent_history.recent_preferences()['enabled'])
        with patch.object(recent_history, 'set_recent_preferences', return_value=False):
            self.assertEqual(self.send('recent.days', 7)['days'], 30)
            self.assertIn('Try again', self.view.note)
        self.assertEqual(self.view.undo, [])

    def test_clear_preserves_preferences_shared_history_and_documents(self):
        document = self.folder / 'Example.txt'
        document.write_text('Example')
        prefs = self.send('recent.days', 90)
        store = recent_history.recent_directory() / 'history.json'
        state = json.loads(store.read_text())
        state['items'] = [dict(path=str(document), apps={'Editor': 1786500000})]
        store.write_text(json.dumps(state))
        xbel = recent_history.recent_xbel_path()
        xbel.parent.mkdir()
        xbel.write_text('<xbel/>')
        undo_count = len(self.view.undo)
        self.assertEqual(self.send('recent.clear'), prefs)
        self.assertEqual(self.view.note, 'Recent file history cleared.')
        self.assertEqual((self.view.note_for, self.view.note_error), ('recent.clear', False))
        self.assertEqual(len(self.view.undo), undo_count)
        self.assertEqual(json.loads(store.read_text())['items'], [])
        self.assertEqual(xbel.read_text(), '<xbel/>')
        self.assertEqual(document.read_text(), 'Example')


if __name__ == '__main__':
    unittest.main()
