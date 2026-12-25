# SPDX-License-Identifier: GPL-2.0-or-later
"""Subscriber lifetime, back pressure and exact state on the console socket."""
import socket
import unittest
from unittest.mock import Mock
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import testenv
testenv.isolate()

from capture_cli import REPLY_LIMIT
import console_cli as cli
import console_events
from console_server import ConsoleServer


class Streams(unittest.TestCase):
    def setUp(self):
        self.server = s = ConsoleServer.__new__(ConsoleServer)
        s.local_plans = {}
        s.desktop = Mock()
        s.desktop.capture.locked.return_value = False
        s.desktop.file_manager._session_modal_blocking.return_value = False
        s.clients = {}
        s.waiters = set()
        s.glib = Mock()
        s.handle = Mock(return_value=dict(lines=['Ready'], jobs=[]))
        self.events = s.events = console_events.Subscriptions(s)
        self.assertCountEqual(cli.automation.TOPICS, console_events.TOPICS)

    def connect(self, topic='jobs'):
        peer, client = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        self.addCleanup(client.close)
        self.addCleanup(self.server._close, peer)
        peer.setblocking(False)
        client.settimeout(.5)
        self.server.clients[peer] = 1
        self.events.add(peer, topic)
        return peer, client

    def test_first_frame_coalescing_and_last_disconnect(self):
        s = self.server
        one, a = self.connect()
        two, b = self.connect()
        self.events.jobs_changed()
        s.glib.idle_add.assert_called_once()
        self.events._refresh('jobs')
        self.assertEqual(cli.receive(a), cli.receive(b))
        self.events._refresh('jobs')
        a.setblocking(False)
        with self.assertRaises(BlockingIOError):
            a.recv(1)
        s._expire(one)
        self.assertIn(one, s.clients)
        a.close()
        self.assertFalse(s._receive(0, 0, one))
        s.desktop.activities.remove_listener.assert_not_called()
        self.events.jobs_changed()
        s._close(two)
        s.desktop.activities.remove_listener.assert_called_once()
        self.assertFalse(self.events.pending or self.events.peers or self.events.last or s.waiters)

    def test_lock_between_snapshot_and_delivery(self):
        peer, client = self.connect('windows')
        with unittest.mock.patch('console_scenes.dispatch') as dispatch:
            self.events._refresh('windows')
            self.server.desktop.capture.locked.return_value = True
            dispatch.call_args.args[2](dict(lines=['Private title']), None)
        with self.assertRaisesRegex(RuntimeError, 'Session unavailable'):
            cli.receive(client)
        self.assertNotIn(peer, self.server.clients)
        self.server.desktop.switcher.remove_windows_listener.assert_called_once()

    def test_back_pressure_and_size(self):
        peer, client = self.connect()
        peer.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 4096)
        for i in range(50):
            self.server.handle.return_value = dict(lines=[str(i), 'x'*1024])
            self.events._refresh('jobs')
        self.assertNotIn(peer, self.server.clients)
        _, client = self.connect()
        self.server.handle.return_value = dict(lines=['x'*REPLY_LIMIT])
        self.events._refresh('jobs')
        with self.assertRaisesRegex(RuntimeError, 'Too many'):
            cli.receive(client)

    def test_only_allowlisted_topics_and_bounded_peers(self):
        with self.assertRaises(ValueError):
            self.connect('open')
        for _ in range(8):
            self.connect()
        with self.assertRaises(ValueError):
            self.connect()
        self.assertEqual(len(self.events.peers), 8)
