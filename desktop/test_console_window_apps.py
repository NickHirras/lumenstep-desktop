# SPDX-License-Identifier: GPL-2.0-or-later
"""What Activity Monitor hears about windows: a number and an answer, never a title."""
import json
import os
import socket
import sys
import unittest
from unittest.mock import Mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

import console_cli as cli
from console_server import ConsoleServer, window_apps

WINDOWS = [
    dict(id=1, pid=40, title='Private title', app_id='Editor', unresponsive=False),
    dict(id=2, pid=40, title='Another', app_id='Editor', unresponsive=True),
    dict(id=3, pid=50, title='Mail', app_id='Mail'),
    dict(id=4, pid=0, title='Unknown', app_id='', unresponsive=True),
    dict(id=5, title='No number', unresponsive=True),
]


class WindowApps(unittest.TestCase):
    def ask(self, windows, locked=False):
        s = ConsoleServer.__new__(ConsoleServer)
        s.local_plans, s.clients, s.waiters = {}, {}, set()
        s.desktop, s.glib, s.events = Mock(), Mock(), Mock()
        s.schedule_source = None
        s.desktop.capture.locked.return_value = locked
        s.desktop.file_manager._session_modal_blocking.return_value = False
        s.desktop.switcher.snapshot_session.side_effect = lambda callback: callback(windows)
        peer, client = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        self.addCleanup(client.close)
        self.addCleanup(peer.close)
        client.settimeout(1)
        s.clients[peer] = 1
        client.send(json.dumps(dict(argv=['_window_apps'])).encode())
        s._receive(0, 0, peer)
        # Activity Monitor asks at every reading. Nothing else may start to tick for it.
        s.glib.timeout_add_seconds.assert_not_called()
        return client

    def test_one_silent_window_marks_its_process(self):
        self.assertEqual(window_apps(WINDOWS)['windows'],
                         [dict(pid=40, responding=False), dict(pid=50, responding=True)])

    def test_reply_has_no_titles(self):
        reply = cli.receive(self.ask(WINDOWS))
        self.assertEqual(reply, window_apps(WINDOWS))
        self.assertNotIn('itle', json.dumps(reply))

    def test_no_answer_is_an_error_and_not_an_empty_desktop(self):
        with self.assertRaisesRegex((RuntimeError, ValueError), 'did not answer'):
            cli.receive(self.ask(None))

    def test_a_locked_desktop_says_nothing(self):
        with self.assertRaises((RuntimeError, ValueError)):
            cli.receive(self.ask(WINDOWS, locked=True))


if __name__ == '__main__':
    unittest.main()
