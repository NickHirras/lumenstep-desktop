# SPDX-License-Identifier: GPL-2.0-or-later
"""Stable command identity, private keyboard profiles and conflict boundaries."""
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()
from input_devices import DEFAULT_KEYS, Profile, app_command, write


class Shortcuts(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)
        self.profile = Profile(self.home / 'runtime', self.home)
        self.profile.start()
        self.path = self.profile.config / 'shortcuts.json'
        self.app = 'org.example.Drawing'
        self.crop = self.offer(self.app, 'crop:', 'Crop', [])
        self.save = self.offer(self.app, 'save:', 'Save', ['Ctrl+S'])

    def offer(self, app, command, title, defaults):
        name, row = app_command(app, command, 'Drawing', title, defaults)
        self.profile.offer_commands(app, {name: row}, {'Ctrl+O': 'Open…'})
        return name

    def change(self, edits):
        self.profile.change('appShortcuts', edits)

    def test_edit_is_scoped_and_saves_only_customized_commands(self):
        second = self.offer('org.example.Paint', 'crop:', 'Crop', [])
        self.change({self.crop: ['Ctrl+K', 'Ctrl+Alt+D'], second: ['Ctrl+K']})
        self.assertEqual(self.crop, self.offer(self.app, 'crop:', 'Recadrer', []))
        fresh = Profile(self.home / 'later', self.home)
        fresh.start()
        self.assertNotIn(self.save, fresh.app_catalog)
        self.assertNotIn('Save', fresh.path.read_text())
        with self.assertRaises(ValueError):
            fresh.change('appShortcuts', {self.crop: ['Ctrl+S']})
        self.assertEqual(len({r[2] for r in fresh.snapshot()['shortcutCommands'] if r[0].startswith('app-')}), 2)
        self.assertEqual(json.loads((fresh.config / 'shortcuts.json').read_text())['applications'],
                         {self.app: {'crop:': ['Ctrl+K', 'Ctrl+Alt+D']}, 'org.example.Paint': {'crop:': ['Ctrl+K']}})
        with patch('input_devices.reload_compositor', return_value=True):
            fresh.change('shortcuts', dict(DEFAULT_KEYS, arrange=['Ctrl+Super+Z']))
        self.assertIn('applications', json.loads((fresh.config / 'shortcuts.json').read_text()))
        fresh.change('appShortcuts', {})
        self.assertNotIn('appShortcuts', json.loads(fresh.path.read_text()))

    def test_atomic_reassign_disable_and_restore(self):
        with patch('input_devices.reload_compositor', side_effect=AssertionError):
            self.change({self.crop: ['Ctrl+S'], self.save: []})
            self.assertEqual(json.loads(self.path.read_text())['applications'][self.app],
                             {'save:': [], 'crop:': ['Ctrl+S']})
            self.change({self.save: ['Ctrl+S']})
        self.assertEqual(json.loads(self.path.read_text()), DEFAULT_KEYS)

    def test_reject_malformed_and_conflicting_edits(self):
        terminal = self.offer('org.lumenstep.terminal', 'copy:', 'Copy', ['Ctrl+Shift+C'])
        for keys in (['Ctrl+S'], ['Ctrl+O'], ['Alt+D'], ['Super+L'], ['K'], ['Ctrl+foo'],
                     ['Ctrl+K', 'Ctrl+K'], ['Ctrl+A', 'Ctrl+B', 'Ctrl+C'], [[]], None, 2):
            with self.subTest(keys=keys), self.assertRaises(ValueError):
                self.change({self.crop: keys})
        for edits in ({'bogus': []}, {terminal: ['Ctrl+C']}, {self.crop: ['Ctrl+E'], self.save: ['Ctrl+E']}):
            with self.assertRaises(ValueError):
                self.change(edits)
        self.change({self.crop: ['Ctrl+Alt+K']})
        with self.assertRaises(ValueError):
            self.profile.change('shortcuts', dict(DEFAULT_KEYS, arrange=['Ctrl+Alt+K']))
        saved = json.loads(self.profile.path.read_text())
        saved['appShortcuts'][self.crop]['command'] = 'another:'
        self.profile.path.write_text(json.dumps(saved))
        self.assertFalse(Profile(self.home / 'later', self.home).snapshot()['appShortcuts'])

    def test_storage_failure_restores_runtime(self):
        def fail(path, data):
            if path == self.profile.path:
                raise OSError()
            write(path, data)
        with patch('input_devices.write', side_effect=fail), self.assertRaises(OSError):
            self.change({self.crop: ['Ctrl+K']})
        self.assertEqual(json.loads(self.path.read_text()), DEFAULT_KEYS)
        self.assertFalse(self.profile.snapshot()['appShortcuts'])

    def test_transient_identifiers_are_not_commands(self):
        for app, selector in ((':1.2', 'run'), ('', 'run'), ('123', 'run'), (self.app, '42'),
                              (self.app, '/tmp/name'), (self.app, ''), (self.app, 'a' * 1000)):
            self.assertIsNone(app_command(app, selector, 'Sample', 'Run', []))
