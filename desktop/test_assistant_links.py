# SPDX-License-Identifier: GPL-2.0-or-later
"""What a reply names: looking at paths and opening them, through the broker's own commands."""
from __future__ import annotations

import os
from pathlib import Path
import sys
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import testenv
testenv.isolate()

from assistant_broker import AssistantBroker
import assistant_links
from test_assistant_checkpoints import CheckpointCase

PNG = b'\x89PNG\r\n\x1a\n' + bytes(24)


class LinkTests(CheckpointCase):
    def setUp(self):
        super().setUp()
        self.opened: list = []
        self.desktop = SimpleNamespace(open=lambda name, args=None: self.opened.append((name, args)))
        self.broker = AssistantBroker(
            self.desktop, runtime_dir=self.runtime, out_dir=self.runtime, home_dir=self.home, personal=True,
            pref_path=self.home / 'prefs.json', threads_path=self.home / 'threads.json')
        self.addCleanup(self.broker.shutdown)
        self.tid = self.broker.active_thread_id

    def look(self, *paths) -> dict:
        found = self.broker.look_at_links(self.tid, [str(p) for p in paths])['found']
        return found[str(paths[0])] if len(paths) == 1 else found

    def test_says_what_is_there(self):
        text, picture = self.write('src/a.py', 'x\n'), self.write('b.png', PNG)
        self.assertEqual(self.look(text)['kind'], 'file')
        self.assertEqual(self.look(picture)['kind'], 'picture')
        self.assertEqual(self.look(self.write('text.png', 'not a picture'))['kind'], 'file')
        self.assertEqual(self.look(self.project)['kind'], 'folder')
        self.assertEqual(self.look(self.project / 'gone.py'), {'kind': 'missing'})
        before = self.look(picture)['mark']
        picture.write_bytes(PNG * 2)
        self.assertNotEqual(self.look(picture)['mark'], before)
        os.mkfifo(self.project / 'pipe')
        self.assertEqual(self.look(self.project / 'pipe'), {'kind': 'other'})
        self.assertEqual(self.look('relative.py'), {'kind': 'missing'})
        self.assertEqual(self.broker.look_at_links(self.tid, 'x')['found'], {})
        self.assertEqual(self.broker.look_at_links(self.tid, [3, None])['found'], {})
        self.assertEqual(len(self.broker.look_at_links(self.tid, [f'/x/{n}' for n in range(900)])['found']), assistant_links.MAX_LOOKS)

    def test_keys_stay_private_by_name_and_through_links(self):
        key = self.home / '.ssh/id.png'
        key.parent.mkdir()
        key.write_bytes(PNG)
        link = self.project / 'shot.png'
        link.symlink_to(key)
        for path in (key, link, self.home / '.ssh', self.home / '.ssh/never-was', self.project / '.env',
                     self.project / '../../.ssh/id.png'):
            with self.subTest(path=path):
                self.assertEqual(self.look(path), {'kind': 'private'})
                with self.assertRaisesRegex(ValueError, 'sign-ins and keys'):
                    self.broker.open_link(self.tid, str(path))
        self.assertEqual(self.opened, [])

    def test_shows_and_never_runs(self):
        script = self.write('run.sh', '#!/bin/sh\nrm -rf ~\n')
        script.chmod(0o755)
        entry = self.write('app.desktop', '[Desktop Entry]\nExec=sh\n')
        binary = self.write('tool', b'\x7fELF\0\0')
        binary.chmod(0o755)
        for path, line, opened in (
                (script, 2, ('Editor', ['-LumenLine', '2', str(script)])),
                (entry, 0, ('Editor', ['-LumenLine', '1', str(entry)])),
                (binary, 0, ('Files', ['--select', str(binary)])),
                (self.project, 0, ('Files', [str(self.project)])),
                (self.write('b.png', PNG), 0, ('Preview', [str(self.project / 'b.png')])),
                (self.write('c.pdf', b'%PDF-1.7\n\0'), 0, ('Preview', [str(self.project / 'c.pdf')]))):
            with self.subTest(path=path.name):
                self.opened.clear()
                self.assertEqual(self.broker.open_link(self.tid, str(path), line)['app'], opened[0])
                self.assertEqual(self.opened, [opened])

    def test_asks_the_editor_that_runs(self):
        asked = []
        self.desktop.mcp = SimpleNamespace(_dbus_app_mcp_perform=lambda *args: asked.append(args) or {'ok': True})
        path = self.write('a.py', 'x\n')
        self.broker.open_link(self.tid, str(path), 7)
        self.assertEqual((asked, self.opened), ([('org.lumenstep.editor', 'open_file', {'path': str(path), 'line': 7})], []))

    def test_refuses_what_is_gone_locked_or_hidden(self):
        path = self.write('a.py', 'x\n')
        with self.assertRaisesRegex(ValueError, '“gone.py” is no longer here'):
            self.broker.open_link(self.tid, str(self.project / 'gone.py'))
        self.broker.set_presentation_hidden(True)
        for call in (lambda: self.broker.open_link(self.tid, str(path)), lambda: self.broker.look_at_links(self.tid, [str(path)])):
            with self.assertRaisesRegex(RuntimeError, 'hidden'):
                call()
        self.broker.set_presentation_hidden(False)
        (self.runtime / 'locked').touch()
        with self.assertRaisesRegex(RuntimeError, 'locked'):
            self.broker.open_link(self.tid, str(path))
        self.assertEqual(self.opened, [])

    def test_a_place_that_never_answers_keeps_nobody_waiting(self):
        answers, stuck = [], threading.Event()
        self.addCleanup(stuck.set)
        with patch.object(self.broker, '_reply', lambda conn, payload: answers.append(payload)), \
                patch.object(assistant_links, 'look', lambda path, home: stuck.wait(20) and {'kind': 'missing'}):
            began = time.monotonic()
            self.broker._dispatch_ui_op({'op': 'look_at_links', 'thread_id': self.tid, 'paths': ['/slow/x'], 'request': 4})
            self.assertLess(time.monotonic() - began, 1)
            self.assertEqual(answers, [])
            stuck.set()
            deadline = time.monotonic() + 5
            while not answers and time.monotonic() < deadline:
                time.sleep(.005)
        self.assertEqual(answers, [{'op': 'look_at_links', 'thread_id': self.tid, 'request': 4, 'ok': True,
                                    'found': {'/slow/x': {'kind': 'missing'}}}])


if __name__ == '__main__':
    unittest.main()
