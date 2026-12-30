# SPDX-License-Identifier: GPL-2.0-or-later
"""Windows of an app that Activity Monitor paused: put away first, and the app woken when one comes back."""
import json
import os
import signal
import socket
import sys
import unittest
from unittest.mock import Mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_cli as cli
from console_server import ConsoleServer, paused_unit
from paused_apps import PausedApps

ME = os.getppid()       # A process that is there, as a paused one is, and not this one.
UNIT = 'app-lumen-Editor-40.scope'


class Switcher:
    def __init__(self, windows):
        self.windows, self.listeners, self.minimized, self._pid_by_id = windows, [], [], {}

    def snapshot_session(self, callback):
        callback(self.windows)

    def minimize_view(self, view):
        self.minimized.append(view)

    def add_windows_listener(self, callback):
        self.listeners.append(callback)
        callback([dict(w, pid=None) for w in self.windows])     # The list it has, which may be an old one.

    def remove_windows_listener(self, callback):
        self.listeners.remove(callback)

    def tell(self, *windows):
        for callback in list(self.listeners):
            callback(list(windows))


class Paused(unittest.TestCase):
    def setUp(self):
        self.switcher = Switcher([dict(id=1, pid=ME, minimized=False), dict(id=2, pid=ME, minimized=True),
                                  dict(id=3, pid=ME + 1, minimized=False)])
        self.woken, self.continued, self.done = [], [], []
        self.paused = PausedApps(self.switcher, wake=self.woken.append,
                                 resume=lambda pid, number: self.continued.append((pid, number)))

    def pause(self, unit=UNIT):
        self.paused.pause(unit, [ME, 1, 0], lambda: self.done.append(True))

    def test_only_its_open_windows_are_put_away_before_the_answer(self):
        self.pause()
        self.assertEqual((self.switcher.minimized, self.done), ([1], [True]))

    def test_a_list_from_before_they_left_wakes_nothing(self):
        self.pause()
        self.switcher.tell(dict(id=1, pid=ME, minimized=False))
        self.switcher.tell(dict(id=1, pid=ME, minimized=True))
        self.assertEqual(self.woken, [])
        self.assertTrue(self.paused.listening)

    def test_a_window_that_comes_back_wakes_its_unit_once(self):
        self.pause()
        self.switcher.tell(dict(id=1, pid=ME, minimized=True))
        self.switcher.tell(dict(id=1, pid=ME, minimized=False), dict(id=3, pid=ME + 1, minimized=False))
        self.switcher.tell(dict(id=1, pid=ME, minimized=False))
        self.assertEqual((self.woken, self.continued), ([UNIT], []))
        self.assertEqual((self.paused.held, self.switcher.listeners), ({}, []))

    def test_a_window_known_only_by_its_number_counts(self):
        self.pause()
        self.switcher._pid_by_id[2] = ME
        self.switcher.tell(dict(id=1, minimized=True), dict(id=2, minimized=False))
        self.assertEqual(self.woken, [UNIT])

    def test_a_process_stopped_by_itself_is_continued(self):
        self.pause('')
        self.switcher.tell(dict(id=1, pid=ME, minimized=True))
        self.switcher.tell(dict(id=1, pid=ME, minimized=False))
        self.assertEqual((self.woken, self.continued), ([], [(ME, signal.SIGCONT)]))

    def test_resumed_in_activity_monitor_it_is_forgotten(self):
        self.pause()
        self.paused.resumed(UNIT)
        self.switcher.tell(dict(id=1, pid=ME, minimized=False))
        self.assertEqual((self.woken, self.paused.held, self.switcher.listeners), ([], {}, []))

    def test_one_that_ended_is_forgotten(self):
        gone = 2 ** 22 + 7      # Above the highest number a process gets.
        self.paused.pause(UNIT, [gone], lambda: None)
        self.switcher.tell()
        self.assertEqual((self.paused.held, self.switcher.listeners), ({}, []))

    def test_the_desktop_never_puts_itself_away(self):
        self.switcher.windows.append(dict(id=9, pid=os.getpid(), minimized=False))
        self.paused.pause(UNIT, [os.getpid()], lambda: None)
        self.assertEqual((self.switcher.minimized, self.paused.held), ([], {}))

    def test_a_failed_wake_does_not_stop_the_desktop(self):
        self.paused.wake = Mock(side_effect=RuntimeError)
        self.pause()
        self.switcher.tell(dict(id=1, pid=ME, minimized=True))
        self.switcher.tell(dict(id=1, pid=ME, minimized=False))
        self.assertEqual(self.paused.held, {})


class Asked(unittest.TestCase):
    def ask(self, *argv):
        s = ConsoleServer.__new__(ConsoleServer)
        s.local_plans, s.clients, s.waiters = {}, {}, set()
        s.desktop, s.glib, s.events = Mock(), Mock(), Mock()
        s.desktop.capture.locked.return_value = False
        s.desktop.file_manager._session_modal_blocking.return_value = False
        s.desktop.switcher = self.switcher = Switcher([dict(id=1, pid=ME, minimized=False)])
        peer, client = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        self.addCleanup(client.close)
        self.addCleanup(peer.close)
        client.settimeout(1)
        s.clients[peer] = 1
        client.send(json.dumps(dict(argv=list(argv))).encode())
        s._receive(0, 0, peer)
        s.glib.timeout_add_seconds.assert_not_called()      # Nothing starts to tick for it.
        self.server = s
        return cli.receive(client)

    def test_paused_puts_the_windows_away_and_answers(self):
        self.assertEqual(self.ask('_app_paused', UNIT, str(ME)), {})
        self.assertEqual((self.switcher.minimized, self.server.paused.held), ([1], {ME: UNIT}))

    def test_one_process_without_a_unit(self):
        self.ask('_app_paused', '-', str(ME))
        self.assertEqual(self.server.paused.held, {ME: ''})

    def test_resumed_answers(self):
        self.assertEqual(self.ask('_app_resumed', UNIT), {})

    def test_what_is_no_unit_is_refused(self):
        for name in ('../x.scope', 'a b.scope', 'user@1000.target', '', 'x' * 300 + '.scope'):
            with self.assertRaises(ValueError, msg=name):
                paused_unit(name)
        with self.assertRaises((RuntimeError, ValueError)):
            self.ask('_app_paused', 'rm -rf.scope', str(ME))
        self.assertEqual(self.switcher.minimized, [])


if __name__ == '__main__':
    unittest.main()
