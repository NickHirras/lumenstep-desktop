# SPDX-License-Identifier: GPL-2.0-or-later
"""Same-seat event streams. Only the shell instantiates Subscriptions."""
import json

from capture_cli import REPLY_LIMIT

TOPICS = ('workspace', 'windows', 'jobs', 'notifications')


class Subscriptions:
    def __init__(self, server):
        self.server = server
        self.desktop = server.desktop
        self.peers = {}
        self.last = {}
        self.pending = {}

    def add(self, peer, topic):
        if topic not in TOPICS:
            raise ValueError('Unknown event topic.')
        if len(self.peers) >= 8:
            raise ValueError('Close another event stream first.')
        first = topic not in self.peers.values()
        self.peers[peer] = topic
        self.server.waiters.add(peer)
        if first:
            if topic == 'windows':
                self.desktop.switcher.add_windows_listener(self.windows_changed)
            elif topic == 'workspace':
                self.desktop.workspaces.add_listener(self.workspace_changed)
            elif topic == 'jobs':
                self.desktop.activities.add_listener(self.jobs_changed)
        self.changed(topic)

    def remove(self, peer):
        topic = self.peers.pop(peer, None)
        self.last.pop(peer, None)
        if not topic or topic in self.peers.values():
            return
        if topic in self.pending:
            self.server.glib.source_remove(self.pending.pop(topic))
        if topic == 'windows':
            self.desktop.switcher.remove_windows_listener(self.windows_changed)
        elif topic == 'workspace':
            self.desktop.workspaces.remove_listener(self.workspace_changed)
        elif topic == 'jobs':
            self.desktop.activities.remove_listener(self.jobs_changed)

    def windows_changed(self, windows):
        self.changed('windows')

    def workspace_changed(self, state):
        self.changed('workspace')

    def jobs_changed(self):
        self.changed('jobs')

    def changed(self, topic):
        if topic in self.peers.values() and topic not in self.pending:
            self.pending[topic] = self.server.glib.idle_add(self._refresh, topic)

    def check_access(self):
        if self.peers and (self.desktop.capture.locked() or self.desktop.file_manager._session_modal_blocking()):
            for peer in list(self.peers):
                self.server._reply(peer, error='Session unavailable. Restart the event stream after unlocking.')

    def _refresh(self, topic):
        self.pending.pop(topic, None)
        self.check_access()
        peers = [p for p, t in self.peers.items() if t == topic]
        if not peers:
            return False

        def publish(result=None, error=None):
            self.check_access()
            data = json.dumps({'result': result}).encode()
            if len(data) > REPLY_LIMIT:
                error = 'Too many results. Close some windows or activities.'
            for peer in peers:
                if peer not in self.peers:
                    continue
                if error:
                    self.server._reply(peer, error=error)
                elif self.last.get(peer) != data:
                    try:
                        # One nonblocking packet. A slow reader must never stall the shell.
                        peer.send(data)
                        self.last[peer] = data
                    except OSError:
                        self.server._close(peer)

        try:
            if topic in ('workspace', 'windows'):
                import console_scenes
                console_scenes.dispatch(self.desktop, [topic], publish)
            else:
                publish(self.server.handle([topic]))
        except Exception as exc:
            publish(error=f'Cannot read {topic} ({type(exc).__name__}).')
        return False
