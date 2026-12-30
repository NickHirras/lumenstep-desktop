# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline tests against a private Unix socket with snapd-shaped responses."""

import copy
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
from pathlib import Path
import socket
import tempfile
import threading
import time
import unittest
from unittest.mock import patch
from urllib.parse import urlsplit

import snaps


APP = dict(name='sample_demo', title='Sample', id='store-id', revision='12',
           type='app', status='active', confinement='strict', devmode=False,
           apps=[dict(name='sample')], **{'install-date': '2026-12-29T00:00:00Z'})


def edge(interface, plug=None, manual=False):
    return dict(interface=interface, plug=dict(snap=APP['name'], plug=plug or interface),
                slot=dict(snap='snapd', slot=interface), manual=manual)


NETWORK = edge('network', 'client')
BIND = edge('network-bind', 'server', manual=True)
DESKTOP = edge('desktop')
EXTERNAL = edge('network', 'outside')


class SnapdFixture(HTTPServer):
    address_family = socket.AF_UNIX

    def __init__(self, path):
        super().__init__(str(path), Handler)
        self.apps = [copy.deepcopy(APP)]
        self.confinement = 'strict'
        self.active = [NETWORK, BIND, DESKTOP]
        self.undesired = [EXTERNAL]
        self.change = []
        self.fail = None
        self.revision_after_first_change = None

    def server_bind(self):
        self.socket.bind(self.server_address)

    def update(self, action):
        plug, = action['plugs']
        slot, = action['slots']
        self.change.append((action['action'], plug, slot))
        if plug['plug'] == self.fail:
            return
        if action['action'] == 'disconnect':
            match = next(entry for entry in self.active if entry['plug'] == plug and entry['slot'] == slot)
            self.active.remove(match)
            if not match['manual']:
                self.undesired.append(dict(match, manual=True))
        else:
            known = next(entry for entry in (NETWORK, BIND) if entry['plug'] == plug and entry['slot'] == slot)
            self.active.append(dict(known, manual=True))
            self.undesired = [entry for entry in self.undesired if entry['plug'] != plug]
        if self.revision_after_first_change is not None:
            self.apps[0]['revision'] = self.revision_after_first_change


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, data):
        payload = json.dumps(data).encode()
        self.send_response(status)
        self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == '/v2/snaps':
            result = self.server.apps
        elif path == '/v2/snaps/' + APP['name']:
            result = self.server.apps[0]
        elif path == '/v2/system-info':
            result = dict(confinement=self.server.confinement)
        elif path == '/v2/connections':
            result = dict(established=self.server.active, undesired=self.server.undesired)
        elif path.startswith('/v2/changes/'):
            failed = self.server.change[-1][1]['plug'] == self.server.fail
            result = dict(ready=True, status='Error' if failed else 'Done')
        else:
            self.reply(404, dict(type='error'))
            return
        self.reply(200, dict(type='sync', result=result))

    def do_POST(self):
        assert self.path == '/v2/interfaces'
        self.server.update(json.loads(self.rfile.read(int(self.headers['Content-Length']))))
        self.reply(202, dict(type='async', change=str(len(self.server.change))))


class SnapPermissionsTest(unittest.TestCase):
    def setUp(self):
        temporary = self.enterContext(tempfile.TemporaryDirectory(prefix='snap-test-'))
        socket_path = Path(temporary) / 'snapd.socket'
        self.server = self.enterContext(SnapdFixture(socket_path))
        thread = threading.Thread(target=self.server.serve_forever, kwargs={'poll_interval': .02}, daemon=True)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(self.server.shutdown)
        self.state = Path(temporary) / 'state'
        self.enterContext(patch.multiple(snaps, SOCKET=str(socket_path), STATE=self.state))
        # Substitute only the ownership checks so the test runs without sudo.
        original_stat, original_fstat = Path.lstat, snaps.os.fstat

        def as_owned_by_root(info):
            fields = list(info)
            fields[4] = 0
            return snaps.os.stat_result(fields)

        self.enterContext(patch.object(Path, 'lstat', lambda path: as_owned_by_root(original_stat(path))
                                       if path == self.state else original_stat(path)))
        self.enterContext(patch.object(snaps.os, 'fstat',
                                       lambda fd: as_owned_by_root(original_fstat(fd))))
        self.api = snaps.Snapd()

    def row(self):
        result = snaps.request({'op': 'apps'})
        self.assertEqual(result['error'], '')
        row, = result['apps']
        return row

    def change(self, allowed):
        snaps.apply(self.api, self.state, APP['name'], allowed)

    def test_inventory_and_restore_exact_connections(self):
        row = self.row()
        self.assertTrue(row['allowed'])
        self.assertEqual(row['kind'], 'snap')
        self.assertEqual(row['id'], 'sample_demo')
        self.assertEqual(row['name'], 'Sample')
        self.change(False)
        self.assertEqual(self.server.active, [DESKTOP])
        self.assertEqual(self.row()['status'], 'blocked')
        self.assertFalse(self.row()['allowed'])
        self.change(True)
        self.assertEqual(self.row()['status'], 'default')
        self.assertEqual([(action, plug['plug']) for action, plug, _ in self.server.change],
                         [('disconnect', 'client'), ('disconnect', 'server'),
                          ('connect', 'client'), ('connect', 'server')])
        self.assertEqual(self.server.undesired, [EXTERNAL])

    def test_partial_failure_reports_live_state_and_retry(self):
        self.server.fail = 'server'
        with self.assertRaisesRegex(snaps.SnapError, 'Could not finish'):
            self.change(False)
        self.assertEqual(self.row()['status'], 'partial')
        self.assertTrue(self.row()['allowed'])
        self.server.fail = None
        self.change(False)
        self.assertEqual(self.row()['status'], 'blocked')
        self.server.fail = 'server'
        with self.assertRaisesRegex(snaps.SnapError, 'Could not finish'):
            self.change(True)
        self.assertEqual(self.row()['status'], 'partial')
        self.server.fail = None
        self.change(True)
        self.assertEqual(self.row()['status'], 'default')
        self.assertEqual(self.server.undesired, [EXTERNAL])

    def test_externally_disconnected_never_granted(self):
        self.server.active = [DESKTOP]
        self.server.undesired.append(NETWORK)
        self.assertEqual(self.row()['status'], 'external')
        with self.assertRaisesRegex(snaps.SnapError, 'No standard network'):
            self.change(True)
        self.assertEqual(self.server.change, [])

    def test_classic_devmode_partial_host_and_unknown_interfaces_are_read_only(self):
        for updates, system, extra, reason in (
                (dict(confinement='classic'), 'strict', [], snaps.CONFINEMENT),
                (dict(devmode=True), 'strict', [], snaps.CONFINEMENT),
                ({}, 'partial', [], snaps.CONFINEMENT),
                ({}, 'strict', [edge('network-control')], snaps.OTHER),
                ({}, 'strict', [edge('future-interface')], snaps.OTHER)):
            with self.subTest(updates=updates, system=system, extra=extra):
                self.server.apps = [dict(APP, **updates)]
                self.server.confinement = system
                self.server.active = [NETWORK, DESKTOP, *extra]
                self.assertFalse(self.row()['editable'])
                self.assertEqual(self.row()['reason'], reason)
                with self.assertRaises(snaps.SnapError):
                    self.change(False)
                self.assertEqual(self.server.change, [])

    def test_refresh_retains_only_auto_connections_with_snapd_markers(self):
        self.change(False)
        self.server.apps[0]['revision'] = '13'
        self.assertEqual(self.row()['status'], 'blocked')
        self.change(True)
        self.assertEqual(self.server.change[-1][1]['plug'], 'client')
        self.assertEqual(len(self.server.change), 3)

    def test_replacement_or_missing_marker_cannot_restore_old_permission(self):
        self.change(False)
        self.server.apps[0]['revision'] = '13'
        self.server.undesired = [EXTERNAL]
        self.assertEqual(self.row()['status'], 'external')
        with self.assertRaises(snaps.SnapError):
            self.change(True)
        self.server.undesired.append(NETWORK)
        self.server.apps[0]['id'] = 'different-store-id'
        with self.assertRaises(snaps.SnapError):
            self.change(True)
        self.assertEqual(len(self.server.change), 2)

    def test_snapd_may_omit_empty_connection_sets(self):
        for data in ({}, dict(established=None, undesired=None),
                     dict(established=[], undesired=[])):
            with patch.object(self.api, 'call', return_value=data):
                self.assertEqual(snaps.Permissions.read(self.api), snaps.Permissions({}, set()))

    def test_changes_stop_if_revision_changes_during_operation(self):
        self.server.revision_after_first_change = '13'
        with self.assertRaisesRegex(snaps.SnapError, 'changed'):
            self.change(False)
        self.assertEqual(len(self.server.change), 1)

    def test_authorization_and_invalid_identity(self):
        with patch.object(snaps.os, 'geteuid', return_value=501), \
             patch.object(snaps.sys.stdin, 'isatty', return_value=False), \
             patch.object(snaps.subprocess, 'run', return_value=snaps.subprocess.CompletedProcess([], 126)) as run:
            result = snaps.request(dict(op='app', id=APP['name'], allowed=False))
            self.assertEqual(result['error'], 'An administrator must approve Snap network changes.')
            self.assertEqual(run.call_args.args[0], [snaps.AS_ROOT, snaps.HELPER, APP['name'], 'block'])
            snaps.request(dict(op='app', id='--foo', allowed=False))
            snaps.request(dict(op='app', id=APP['name'], allowed='false'))
            self.assertEqual(run.call_count, 1)

    def test_non_root_writable_record_is_rejected(self):
        self.change(False)
        (self.state / APP['name']).chmod(0o666)
        row = self.row()
        self.assertFalse(row['editable'])
        self.assertEqual(row['status'], 'unavailable')
        with self.assertRaises(snaps.SnapError):
            self.change(True)
        self.assertEqual(len(self.server.change), 2)

    def test_timed_out_change_is_not_repeated(self):
        with patch.object(time, 'monotonic', return_value=3):
            with self.assertRaisesRegex(snaps.SnapError, 'still running'):
                self.api.modify(snaps.reference(NETWORK), 'disconnect', 2)
        self.assertEqual(len(self.server.change), 1)


if __name__ == '__main__':
    unittest.main()
