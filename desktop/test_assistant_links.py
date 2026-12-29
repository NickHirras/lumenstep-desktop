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
import protected_paths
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

    def test_assistants_own_records_stay_private(self):
        base = {'XDG_DATA_HOME': str(self.home / 'data'), 'XDG_STATE_HOME': str(self.home / 'state')}
        self.enterContext(patch.dict(os.environ, base))
        records = [protected_paths.assistant_history(self.home), protected_paths.assistant_steps(self.home) / self.tid]
        for place in records:
            place.mkdir(parents=True, exist_ok=True)
            (place / 'kept.json').write_text('{}')
            link = self.project / f'{place.name}.json'
            link.symlink_to(place / 'kept.json')
            for path in (place, place / 'kept.json', link):
                with self.subTest(path=path):
                    self.assertEqual(self.look(path), {'kind': 'own'})
                    with self.assertRaisesRegex(ValueError, '^Assistant keeps this file to itself.$'):
                        self.broker.open_link(self.tid, str(path))
        self.assertEqual(self.opened, [])

    def test_a_name_with_control_characters_opens_nowhere(self):
        # Files takes its first targets from one text with a line for each.
        for name, content in (('a\n/etc/passwd', None), ('b\r.txt', 'x\n'), ('c\x1b.png', PNG), ('d\x7f.bin', b'\0'), ('e\t.pdf', b'%PDF-1.7\n')):
            path = self.project / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.mkdir() if content is None else path.write_bytes(content if isinstance(content, bytes) else content.encode())
            link = self.project / 'plain'
            link.unlink(missing_ok=True)
            link.symlink_to(path)
            for place in (link, path):
                with self.subTest(name=name, place=place.name):
                    self.assertEqual(self.look(place), {'kind': 'hidden'})
                    with self.assertRaisesRegex(ValueError, 'hidden characters'):
                        self.broker.open_link(self.tid, str(place))
        self.assertEqual(self.opened, [])

    def test_reads_the_file_that_was_looked_at(self):
        path, other = self.write('a.txt', 'words\n'), self.write('b.txt', PNG)
        real_open = os.open

        def swapped(place, *args, **kwargs):
            if place == str(path):
                os.replace(other, path)
            return real_open(place, *args, **kwargs)

        fact = self.look(path)
        with patch.object(assistant_links.os, 'open', swapped):
            self.assertEqual(self.look(path), {'kind': 'missing'})
            other.write_bytes(PNG)
            with patch.object(assistant_links, 'look', lambda *args: fact), self.assertRaisesRegex(ValueError, 'no longer here'):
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
                self.assertEqual(self.opened, [(opened[0], ['-LumenGuarded', 'YES', *opened[1]])])

    def test_asks_the_editor_that_runs(self):
        asked = []
        self.desktop.mcp = SimpleNamespace(_dbus_app_mcp_perform=lambda *args: asked.append(args) or {'ok': True})
        path = self.write('a.py', 'x\n')
        self.broker.open_link(self.tid, str(path), 7)
        self.assertEqual((asked, self.opened), ([('org.lumenstep.editor', 'open_file', {'path': str(path), 'line': 7})], []))
        # What a running app refuses is said, and the app is not started over it.
        self.desktop.mcp = SimpleNamespace(_dbus_app_mcp_perform=lambda *args: {'ok': False, 'error': 'Finish the sheet first.'})
        with self.assertRaisesRegex(ValueError, 'Finish the sheet first.'):
            self.broker.open_link(self.tid, str(path), 7)
        self.assertEqual(self.opened, [])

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

    def lock(self) -> None:
        (self.runtime / 'locked').touch()
        self.broker.on_lock()

    def lock_and_unlock(self) -> None:
        self.lock()
        (self.runtime / 'locked').unlink()

    def share(self) -> None:
        self.broker.set_presentation_hidden(True)

    def share_and_stop(self) -> None:
        self.share()
        self.broker.set_presentation_hidden(False)

    def undo(self) -> None:
        (self.runtime / 'locked').unlink(missing_ok=True)
        self.broker.set_presentation_hidden(False)

    def test_nothing_opens_or_is_told_when_the_screen_was_locked_or_shared_meanwhile(self):
        path = self.write('a.py', 'x\n')
        look = assistant_links.look
        for meanwhile in (self.lock, self.lock_and_unlock, self.share, self.share_and_stop):
            asked, answers, waiting, go_on = [], [], threading.Event(), threading.Event()
            self.desktop.mcp = SimpleNamespace(_dbus_app_mcp_perform=lambda *args: asked.append(args) or {'ok': True})

            def slowly(place, home):
                waiting.set()
                go_on.wait(10)
                return look(place, home)

            with self.subTest(meanwhile=meanwhile.__name__), \
                    patch.object(self.broker, '_reply', lambda conn, payload: answers.append(payload)), \
                    patch.object(assistant_links, 'look', slowly):
                self.broker._dispatch_ui_op({'op': 'open_link', 'thread_id': self.tid, 'path': str(path), 'request': 1})
                self.broker._dispatch_ui_op({'op': 'look_at_links', 'thread_id': self.tid, 'paths': [str(path)], 'request': 2})
                self.assertTrue(waiting.wait(5))
                meanwhile()
                go_on.set()
                deadline = time.monotonic() + 5
                while len(answers) < 2 and time.monotonic() < deadline:
                    time.sleep(.005)
                self.assertEqual([(a['ok'], 'found' in a, 'path' in a) for a in answers], [(False, False, False)] * 2)
                self.assertEqual((asked, self.opened), ([], []))
            self.undo()

    def test_the_desktop_asks_once_more_before_it_starts_an_app(self):
        picture = self.write('b.png', PNG)
        for meanwhile in (self.lock, self.lock_and_unlock, self.share, self.share_and_stop):
            later = []
            with self.subTest(meanwhile=meanwhile.__name__), patch.object(self.broker, '_run_on_desktop_main', later.append):
                self.broker.open_link(self.tid, str(picture))
                meanwhile()
                later[0]()
                self.assertEqual(self.opened, [])
            self.undo()
        self.broker.open_link(self.tid, str(picture))
        self.assertEqual(len(self.opened), 1)

    def test_another_file_under_the_same_name_is_another_mark(self):
        first, second = self.write('one.png', PNG), self.write('two.png', PNG)
        for path in (first, second):
            os.utime(path, (1000, 1000))
        link = self.project / 'latest.png'
        link.symlink_to(first)
        before = self.look(link)
        link.unlink()
        link.symlink_to(second)
        after = self.look(link)
        self.assertNotEqual((before['path'], before['mark']), (after['path'], after['mark']))
        # The same name, length and times for another file.
        third = self.write('three.png', PNG)
        os.utime(third, (1000, 1000))
        os.replace(third, second)
        self.assertNotEqual(self.look(link)['mark'], after['mark'])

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
